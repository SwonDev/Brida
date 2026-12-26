//
//  SenalPrueba.swift — barrera de un solo uso para las pruebas
//
//  Despierta en cuanto se marca, sin sondeo. El plazo de `esperar(techo:)` es
//  solo una red de seguridad para que una prueba no se quede colgada; la
//  sincronización es siempre la señal.
//

import Foundation
import GestorModelosCore
import Synchronization

/// Señal de un solo uso, segura entre hilos y sin dependencia del actor actual.
nonisolated final class SeñalPrueba: @unchecked Sendable {
    private struct Estado {
        var marcada = false
        var esperas: [UUID: CheckedContinuation<Bool, Never>] = [:]
    }

    private let estado = Mutex(Estado())

    /// Marca la señal y despierta a quien espere. Las esperas posteriores
    /// devuelven `true` de inmediato.
    func marcar() {
        let pendientes = estado.withLock { estado -> [CheckedContinuation<Bool, Never>] in
            estado.marcada = true
            let pendientes = Array(estado.esperas.values)
            estado.esperas.removeAll()
            return pendientes
        }
        for espera in pendientes { espera.resume(returning: true) }
    }

    /// Vuelve al estado inicial. Solo se llama entre pruebas, sin esperas vivas.
    func reiniciar() {
        estado.withLock { $0 = Estado() }
    }

    /// Espera a la señal sin plazo: solo despierta por el evento o por la
    /// cancelación de la tarea (devuelve `false` en ese caso).
    func esperar() async -> Bool {
        // Desde una tarea cancelada no se abre la barrera: el manejador de
        // cancelación se dispararía antes de registrar la continuación y esa
        // continuación no se reanudaría nunca.
        if Task.isCancelled { return false }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuacion: CheckedContinuation<Bool, Never>) in
                let resultado = estado.withLock { estado -> Bool? in
                    if estado.marcada { return true }
                    // La cancelación puede llegar entre la comprobación
                    // de arriba y este registro; `onCancel` ya habría
                    // corrido sin nada que reanudar.
                    if Task.isCancelled { return false }
                    estado.esperas[id] = continuacion
                    return nil
                }
                if let resultado { continuacion.resume(returning: resultado) }
            }
        } onCancel: {
            let pendiente = estado.withLock { $0.esperas.removeValue(forKey: id) }
            pendiente?.resume(returning: false)
        }
    }

    /// Espera a la señal y devuelve `false` si venció `techo` segundos o si la
    /// tarea que espera ya estaba cancelada. Solo para pruebas que necesitan
    /// un plazo explícito; el resto usa `esperar()`.
    func esperar(techo: Double) async -> Bool {
        await withTaskGroup(of: Bool.self) { grupo in
            grupo.addTask { [self] in await esperar() }
            grupo.addTask {
                try? await Task.sleep(for: .milliseconds(Int(techo * 1000)))
                return false
            }
            let primera = await grupo.next() ?? false
            grupo.cancelAll()
            return primera
        }
    }
}

/// Ejecutor doble que retiene la primera orden que cumpla el filtro hasta que la
/// prueba lo pide: demuestra si un segundo clic mientras la orden sigue en vuelo
/// lanza otra orden al backend.
nonisolated final class EjecutorRetenido: EjecutorBackend, @unchecked Sendable {
    private let retener: @Sendable (OrdenBackend) -> Bool
    private let respuesta: @Sendable (OrdenBackend) throws -> Data
    private let llegada = SeñalPrueba()
    private let liberar = SeñalPrueba()
    private let estado = Mutex<(ordenes: [OrdenBackend], retenida: Bool)>(([], false))

    init(retener: @escaping @Sendable (OrdenBackend) -> Bool = { _ in true },
         respuesta: @escaping @Sendable (OrdenBackend) throws -> Data) {
        self.retener = retener
        self.respuesta = respuesta
    }

    func esperarRetenida() async {
        _ = await llegada.esperar(techo: 60)
    }

    func liberarRetenida() {
        liberar.marcar()
    }

    func todas() -> [OrdenBackend] {
        estado.withLock { $0.ordenes }
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        let debeRetener = estado.withLock { estado -> Bool in
            estado.ordenes.append(orden)
            guard !estado.retenida, retener(orden) else { return false }
            estado.retenida = true
            return true
        }
        if debeRetener {
            llegada.marcar()
            _ = await liberar.esperar(techo: 60)
        }
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: try respuesta(orden))
    }
}
