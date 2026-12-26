//
//  FueraDelGrupoCooperativo.swift — ejecuta en GCD las pruebas que esperan procesos externos
//

import Foundation
import Testing

/// Ejecutor de tareas sobre la cola global: si un proceso externo retiene un hilo, GCD abre otro. El
/// grupo cooperativo de Swift tiene un hilo por núcleo y no lo hace.
nonisolated final class EjecutorEsperasPrueba: TaskExecutor {
    static let compartido = EjecutorEsperasPrueba()

    func enqueue(_ trabajo: consuming ExecutorJob) {
        let pendiente = UnownedJob(trabajo)
        DispatchQueue.global(qos: .userInitiated).async {
            pendiente.runSynchronously(on: self.asUnownedTaskExecutor())
        }
    }
}

/// Saca del grupo cooperativo las pruebas `nonisolated` que esperan a `codesign`, FFmpeg o Python:
/// ni acaparan el hilo principal ni dejan sin hilos a las demás.
nonisolated struct FueraDelGrupoCooperativo: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(for test: Test, testCase: Test.Case?,
                      performing cuerpo: @concurrent @Sendable () async throws -> Void) async throws {
        try await withTaskExecutorPreference(EjecutorEsperasPrueba.compartido) {
            try await cuerpo()
        }
    }
}

extension Trait where Self == FueraDelGrupoCooperativo {
    nonisolated static var fueraDelGrupoCooperativo: Self { Self() }
}

@Suite("Pruebas que esperan procesos", .fueraDelGrupoCooperativo, .estadoDePruebaPropio)
nonisolated struct FueraDelGrupoCooperativoTests {
    @Test("Más esperas simultáneas que núcleos no se bloquean entre sí")
    func esperasSimultaneas() async {
        let total = ProcessInfo.processInfo.activeProcessorCount + 4
        let llegadas = DispatchSemaphore(value: 0)
        let salida = DispatchSemaphore(value: 0)
        let completas = await withTaskGroup(of: Bool.self) { grupo in
            for _ in 0..<total {
                grupo.addTask {
                    llegadas.signal()
                    return Self.esperar(salida)
                }
            }
            grupo.addTask {
                for _ in 0..<total where !Self.esperar(llegadas) { return false }
                for _ in 0..<total { salida.signal() }
                return true
            }
            return await grupo.allSatisfy { $0 }
        }
        #expect(completas)
    }

    @Test("El cuerpo de la prueba no corre en el hilo principal")
    func fueraDelPrincipal() {
        #expect(!Thread.isMainThread)
    }

    private static func esperar(_ señal: DispatchSemaphore) -> Bool {
        señal.wait(timeout: .now() + 20) == .success
    }
}
