//
//  AlmacenCuentas.swift — Claude Code y Codex: si están, si tienen su sesión abierta y si pueden trabajar solos con ella
//
//  Lo dice cada programa. Brida no entra en ninguna cuenta ni ofrece hacerlo: si falta la sesión, se abre en su programa.
//

import Foundation
import GestorModelosCore
import Observation

@MainActor
@Observable
final class AlmacenCuentas {
    private(set) var programas: [ProgramaConCuenta] = []
    /// Por qué no se ha podido dar o quitar el permiso.
    private(set) var fallo: String?
    /// Se está dando o quitando.
    private(set) var cambiando = false

    @ObservationIgnored private let leer: () async throws -> [ProgramaConCuenta]
    @ObservationIgnored private let permitir: (ProgramaTrabajo, Bool) async throws -> Void
    @ObservationIgnored private var lectura: Task<Void, Never>?
    @ObservationIgnored private var leidas: ContinuousClock.Instant?

    /// Lo que vale una lectura. Preguntárselo a cada programa cuesta un segundo largo.
    private static let vale = Duration.seconds(60)

    init(leer: @escaping () async throws -> [ProgramaConCuenta], permitir: @escaping (ProgramaTrabajo, Bool) async throws -> Void) {
        self.leer = leer
        self.permitir = permitir
    }

    convenience init(cliente: AgentesCliente, ruta: RutaDeLaPersona = .compartida) {
        self.init(leer: { try await cliente.cuentas(await ruta.sesion()) }, permitir: { try await cliente.permitir($0, $1) })
    }

    /// Los que están en este Mac.
    var instalados: [ProgramaConCuenta] { programas.filter(\.instalado) }

    func con(_ programa: ProgramaTrabajo) -> ProgramaConCuenta? { programas.first { $0.programa == programa } }
    func puedeSolo(_ programa: ProgramaTrabajo) -> Bool { con(programa)?.permitidoDesde != nil }

    /// Al enseñar dónde se elige. Sin `ya`, lo que se leyó hace poco sigue valiendo.
    func mirar(ya: Bool = false) async {
        if let lectura { return await lectura.value }
        if !ya, let leidas, leidas.duration(to: .now) < Self.vale { return }
        let nueva = Task {
            do {
                programas = try await leer()
                leidas = .now
            } catch {
                // Sin saber si están, no se ofrecen. Lo que ya se sabía sigue.
            }
        }
        lectura = nueva
        await nueva.value
        lectura = nil
    }

    /// Lo da y lo quita solo la persona.
    func dejarSolo(_ programa: ProgramaTrabajo, _ permite: Bool) async {
        guard !cambiando else { return }
        cambiando = true
        defer { cambiando = false }
        fallo = nil
        do {
            try await permitir(programa, permite)
        } catch {
            fallo = ErrorLegible.causa(error)
        }
        await mirar(ya: true)
    }
}
