//
//  PermisoDeBrida.swift — algo que una sesión de Trabajar quiere hacer con Brida y que decide la persona
//

import Foundation
import GestorModelosCore
import Observation
import SwiftUI

@MainActor
@Observable
final class PermisoDeBrida: Identifiable {
    let confirmacion: ConfirmacionPendienteAsistente
    private(set) var decidiendo = false
    private(set) var error: String?
    /// Escribe la decisión firmada donde la lee el servidor.
    private let firmar: @MainActor (Bool) async throws -> Void
    private let (decision, contar) = AsyncStream<DecisionDePermiso>.makeStream()

    nonisolated let id: String

    init(_ confirmacion: ConfirmacionPendienteAsistente, firmar: @escaping @MainActor (Bool) async throws -> Void) {
        self.confirmacion = confirmacion
        self.firmar = firmar
        id = confirmacion.id
    }

    /// Si no se puede firmar, la tarjeta se queda y dice por qué. Rechazar vale siempre: sin firma tampoco se hace.
    func decidir(_ aprobada: Bool) async {
        guard !decidiendo else { return }
        decidiendo = true
        defer { decidiendo = false }
        do {
            try await firmar(aprobada)
            contar.yield(aprobada ? .permitido : .rechazado)
        } catch {
            if aprobada {
                self.error = switch error {
                case let ErrorDecisionAsistente.firmaNoGenerada(motivo), let ErrorDecisionAsistente.rechazada(motivo): motivo
                default: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.040")
                }
            } else {
                contar.yield(.rechazado)
            }
        }
    }

    /// Lo que decida la persona, o que se ha pasado el plazo del servidor. Si se deja de esperar, cuenta como que no.
    func espera() async -> DecisionDePermiso {
        let plazo = confirmacion.expiraMs.map { Date(timeIntervalSince1970: Double($0) / 1000).timeIntervalSinceNow } ?? 0
        let reloj = Task { [contar] in
            do { try await Task.sleep(for: .seconds(max(0, plazo))) } catch { return }
            contar.yield(.caducado)
        }
        defer { reloj.cancel() }
        for await dicha in decision where !(dicha == .permitido && Task.isCancelled) { return dicha }
        do {
            try await firmar(false)
        } catch {
            // Sin retirarla, caduca sola en el servidor. Tampoco se hace.
        }
        return .rechazado
    }
}

/// Encima del terminal y no en él: aquí decide Brida, no el programa. Sin atajos de teclado, porque la persona puede estar
/// escribiendo en el terminal cuando aparece.
struct TarjetaPermisoBrida: View {
    let permiso: PermisoDeBrida

    var body: some View {
        GeometryReader { sitio in
            TarjetaConfirmacionAsistente(confirmacion: permiso.confirmacion, error: permiso.error, ocupada: permiso.decidiendo, acotada: true) { aprobada in
                Task { await permiso.decidir(aprobada) }
            }
            // Tapa entero el cuadro de escribir de OMP: asomando por los lados parecería parte de él.
            .frame(maxWidth: 760)
            .padding(Estilo.espacioGrupo)
            .frame(width: sitio.size.width, height: sitio.size.height, alignment: .bottom)
        }
        .accessibilityIdentifier("trabajar.permiso-de-brida")
    }
}
