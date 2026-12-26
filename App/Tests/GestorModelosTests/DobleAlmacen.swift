//
//  DobleAlmacen.swift — dobles de `EjecutorBackend` y lector local para el store
//
//  Nunca invoca `modelos-control`: devuelve bytes de las fixtures.
//

import Foundation
import GestorModelosCore

enum DobleAlmacenError: Error { case sinRespuesta(OrdenBackend) }

/// Runner doble: cada orden devuelve una fixture o lanza un error controlado.
struct EjecutorDoble: EjecutorBackend, Sendable {
    typealias Respuesta = Result<RespuestaRunner, RunnerError>
    private let respuestas: @Sendable (OrdenBackend) -> Respuesta?

    init(respuestas: @escaping @Sendable (OrdenBackend) -> Respuesta?) {
        self.respuestas = respuestas
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        guard let respuesta = respuestas(orden) else { throw DobleAlmacenError.sinRespuesta(orden) }
        return try respuesta.get()
    }
}

/// Guarda lo que la app envía al backend y contesta siempre la misma fixture.
actor EjecutorConEntrada: EjecutorBackend {
    private(set) var enviado: [Data] = []
    private let fixture: String

    init(fixture: String) { self.fixture = fixture }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        if let jsonStdin { enviado.append(jsonStdin) }
        return try respuestaFixture(orden, fixture).get()
    }
}

/// Devuelve la fixture indicada para la orden dada (datos ya verificados).
nonisolated func respuestaFixture(_ orden: OrdenBackend, _ nombre: String) -> Result<RespuestaRunner, RunnerError> {
    let datos = try? Fixture.datos(nombre)
    return datos.map { .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: $0)) }
        ?? .failure(.contratoInvalido)
}

/// Lector local doble con los dos archivos permitidos ya decodificados.
struct LectorLocalDoble: LectorArchivosLocales, Sendable {
    var discoDatos: DatosDisco?
    var vigilanteDatos: DatosVigilante?
    var pruebasDatos: [MedicionPrueba] = []
    var auditoriaDatos: [RegistroAuditoriaAsistente] = []

    func pruebas() throws -> [MedicionPrueba] { pruebasDatos }

    func auditoriaAsistente() throws -> [RegistroAuditoriaAsistente] { auditoriaDatos }

    func disco() throws -> DatosDisco {
        guard let discoDatos else { throw ErrorLocal.archivoNoLegible("disco.json") }
        return discoDatos
    }

    func vigilante() throws -> DatosVigilante {
        guard let vigilanteDatos else { throw ErrorLocal.archivoNoLegible("vigilante.json") }
        return vigilanteDatos
    }
}
