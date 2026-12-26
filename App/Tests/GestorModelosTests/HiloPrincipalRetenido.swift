//
//  HiloPrincipalRetenido.swift — ocupa el hilo principal mientras corre un cuerpo de prueba
//

import Foundation

/// Ejecuta `cuerpo` con el hilo principal ocupado, como lo está cuando la interfaz trabaja: si el
/// código probado necesitara ese hilo, no avanzaría. El hilo se suelta al terminar `cuerpo` o, si no
/// termina, a los `techo` segundos. Llámese desde una prueba `nonisolated`.
nonisolated func conHiloPrincipalRetenido<T>(
    techo: TimeInterval = 20, _ cuerpo: () async throws -> T
) async rethrows -> T {
    let retenido = SeñalPrueba()
    let liberar = DispatchSemaphore(value: 0)
    DispatchQueue.main.async {
        retenido.marcar()
        _ = liberar.wait(timeout: .now() + techo)
    }
    defer { liberar.signal() }
    _ = await retenido.esperar()
    return try await cuerpo()
}

/// Ocupa el hilo principal hasta que se cumple `condicion` o pasan `techo` segundos. Devuelve si se cumplió.
@MainActor
func retenerHiloPrincipal(techo: TimeInterval = 20, hasta condicion: () -> Bool) -> Bool {
    let limite = Date().addingTimeInterval(techo)
    while Date() < limite {
        if condicion() { return true }
        Thread.sleep(forTimeInterval: 0.01)
    }
    return condicion()
}
