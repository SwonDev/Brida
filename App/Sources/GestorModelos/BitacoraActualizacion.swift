//
//  BitacoraActualizacion.swift — lo que puede fallar sin cambiar el resultado de una actualización
//
//  El fallo queda en el registro del sistema (categoría «actualizacion») con lo que se intentaba.
//

import Foundation
import GestorModelosCore
import os

nonisolated let bitacora = BitacoraActualizacion()

nonisolated struct BitacoraActualizacion: Sendable {
    private let registro = Logger(subsystem: IdentidadBrida.aplicacion, category: "actualizacion")

    @discardableResult
    func intentar<T>(_ que: StaticString, _ accion: () throws -> T) -> T? {
        do { return try accion() } catch {
            registro.error("\(que, privacy: .public): \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    func anotar(espera: MotivoEsperaActualizacion) {
        registro.info("la actualización espera: \(espera.rawValue, privacy: .public)")
    }

    func anotar(fallo: String) {
        registro.error("la actualización no sigue: \(fallo, privacy: .public)")
    }

    /// Los plazos entre dos versiones no corren con el Mac en reposo: al despertar, una versión sana parecería colgada.
    static let reloj = SuspendingClock()

    /// Una espera cancelada termina antes; quien la pidió vuelve a mirar lo que esperaba.
    static func pausa(_ cuanto: Duration) async {
        do { try await Task.sleep(for: cuanto, clock: reloj) } catch { return }
    }
}
