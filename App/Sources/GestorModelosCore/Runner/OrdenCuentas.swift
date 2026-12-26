//
//  OrdenCuentas.swift — lo que la app puede pedir de los programas que trabajan con la cuenta de la persona
//

import Foundation

public enum OrdenCuentas: Sendable, Equatable {
    /// Con lo que hay en el terminal de la persona: dónde los tiene y dónde está su configuración.
    case ver(RutaDeLaPersona.Sesion)
    /// Que pueda empezar y seguir solo con la cuenta.
    case permitir(ProgramaTrabajo)
    case retirar(ProgramaTrabajo)
    case senales([UUID])

    var argumentos: [String] {
        switch self {
        case .ver(let sesion):
            ["cuentas", "ver", "--camino", sesion.camino] + sesion.cuentas.sorted { $0.key < $1.key }.flatMap { ["--variable", "\($0.key)=\($0.value)"] }
        case .permitir(let programa): ["cuentas", "permitir", programa.rawValue]
        case .retirar(let programa): ["cuentas", "retirar", programa.rawValue]
        case .senales(let sesiones): ["cuentas", "senales"] + sesiones.map { $0.uuidString.lowercased() }
        }
    }

    var bienEscrita: Bool {
        switch self {
        case .ver, .senales: true
        case .permitir(let programa), .retirar(let programa): programa.esDeCuenta
        }
    }
}

extension AgentesCliente {
    /// Se lo pregunta a cada programa: puede tardar unos segundos.
    public func cuentas(_ sesion: RutaDeLaPersona.Sesion) async throws -> [ProgramaConCuenta] {
        let todos: ProgramasConCuenta = try await pedir(.cuentas(.ver(sesion)))
        return todos.programas
    }

    public func permitir(_ programa: ProgramaTrabajo, _ permite: Bool) async throws {
        let _: Permitido = try await pedir(.cuentas(permite ? .permitir(programa) : .retirar(programa)))
    }

    private struct Permitido: Decodable, Sendable { let permitido: Bool }

    public func senales(_ sesiones: [UUID]) async throws -> SenalesDeCuenta { try await pedir(.cuentas(.senales(sesiones))) }

    /// Un modelo de este Mac propone cómo partirlo. No crea ninguna tarea.
    public func repartir(carpeta: String, encargo: String, modelo: String) async throws -> PlanReparto {
        try await pedir(.tareas(.repartir(carpeta: carpeta, encargo: encargo, modelo: modelo)))
    }

    /// Las crea todas o ninguna. `comun`: lo que vale para las que no digan otra cosa.
    public func crear(_ plan: PlanReparto, comun: TareaNueva) async throws -> [UUID] {
        let hechas: Creadas = try await pedir(.tareas(.crearVarias(plan, comun: comun)))
        return hechas.creadas
    }

    private struct Creadas: Decodable, Sendable { let creadas: [UUID] }
}
