//
//  LecturaMotoresBarra.swift — los motores en la barra son los de la app
//
//  Salen de `motores --json`, la misma orden que llena la sección Motores: la versión en uso y la frase las escribe el
//  servicio. Pregunta solo con el panel abierto y cuando ha cambiado algo; lo técnico va a «Copiar diagnóstico».
//

import Foundation
import GestorModelosCore

public enum LecturaMotoresBarra: Sendable, Equatable {
    case leyendo, fallo
    case lista([ResumenMotor])

    /// Los que hay en este Mac: primero lo que pide atención.
    var instalados: [ResumenMotor] { todos.filter { $0.instalado || $0.situacion == .problema } }
    var conActualizacion: [ResumenMotor] { todos.filter(\.hayActualizacion) }
    private var todos: [ResumenMotor] { if case let .lista(motores) = self { motores } else { [] } }

    /// Por qué no se puede elegir ese motor para un modelo; nil si se puede o si aún no se sabe.
    func motivoParaNoElegir(_ motor: String) -> String? {
        todos.first { $0.id == motor }.flatMap { $0.instalado && $0.situacion != .problema ? nil : $0.situacion.texto }
    }
}

/// Lo que se apuntó de cada motor, tal cual, para pedir ayuda. Sin rutas ni claves de nadie.
enum DiagnosticoMotoresBarra {
    static func texto(_ motores: [MotorCatalogo], ahora: Date = Date()) -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let cabecera = [["Brida", version].compactMap(\.self).joined(separator: " "),
                        ProcessInfo.processInfo.operatingSystemVersionString, ahora.formatted(.iso8601)].joined(separator: " · ")
        let filas = motores.filter { ResumenMotor($0).instalado || $0.versionEnDisco != nil }.map { motor in
            [motor.id, motor.versionInstalada, motor.versionDisponible.map { "nueva=" + $0 }, motor.situacion, motor.estado, motor.comprobado]
                .compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " | ")
        }
        return RedaccionDiagnostico.redactar(([cabecera] + filas).joined(separator: "\n"))
    }
}

extension EjecutorBarra {
    public func motores() async throws -> [MotorCatalogo] {
        let respuesta = try await leer(RespuestaMotores.self, .motores)
        guard case .ninguno = respuesta.error else { throw ErrorEjecutorBarra.accionInvalida }
        return respuesta.motores
    }

    /// Lo que ha dado cada modelo con cada motor en este Mac.
    public func medidas() async throws -> RespuestaMedidas { try await leer(RespuestaMedidas.self, .medidas) }

    private func leer<T: Decodable>(_ tipo: T.Type, _ orden: OrdenBackend) async throws -> T {
        try JSONDecoder().decode(tipo, from: Data(try await correr(orden.argumentos, plazo: .seconds(20)).salida.utf8))
    }
}
