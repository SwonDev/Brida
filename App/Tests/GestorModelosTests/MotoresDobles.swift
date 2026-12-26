//
//  MotoresDobles.swift — dobles y fixtures reales de la pantalla Motores
//
//  Las respuestas salen de lecturas reales de `modelos-control` (motores,
//  medidas, uso y propuesta de `motor instalar`). Ninguna prueba invoca al
//  ejecutable real ni abre red; el ejecutor registra órdenes y stdin para
//  probar la allowlist.
//

import Foundation
import GestorModelosCore

nonisolated final class RegistroMotores: @unchecked Sendable {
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

struct EjecutorMotores: EjecutorBackend, Sendable {
    let registro: RegistroMotores
    let respuesta: @Sendable (OrdenBackend) throws -> Data

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        await MainActor.run { registro.registrar(orden, jsonStdin) }
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: try respuesta(orden))
    }
}

nonisolated enum MotoresDoble {
    static func datos(_ nombre: String) throws -> Data { try Fixture.datos(nombre) }

    static func respuesta(registro: RegistroMotores,
                          respuesta: @escaping @Sendable (OrdenBackend) throws -> Data
                          = { _ in Data() }) -> EjecutorMotores {
        EjecutorMotores(registro: registro, respuesta: respuesta)
    }
}
