//
//  EsperasDePrueba.swift — esperas por reloj monotónico con plazo
//
//  Un contador de vueltas se agota antes que la condición cuando la máquina está
//  cargada: cada `Task.yield()` o `sleep` puede tardar segundos. Estas esperas
//  salen en cuanto la condición se cumple y solo se rinden cuando el plazo del
//  reloj monotónico se agota.
//

import Darwin
import Foundation

/// Espera a que el proceso `pid` termine: su salida despierta a `kevent` (`EVFILT_PROC` con `NOTE_EXIT`), sin
/// sondear con esperas fijas. Sirve aunque el proceso no sea hijo de quien llama; el `tope` solo se consume si
/// no llega a terminar.
nonisolated func esperarMuerteDeProceso(_ pid: Int32, tope: TimeInterval = 60) -> Bool {
    guard pid > 0 else { return true }
    func existe() -> Bool {
        if kill(pid, 0) == 0 { return true }
        return errno != ESRCH
    }
    if !existe() { return true }
    let cola = kqueue()
    guard cola >= 0 else { return false }
    defer { close(cola) }
    var cambio = kevent()
    cambio.ident = UInt(pid)
    cambio.filter = Int16(EVFILT_PROC)
    cambio.flags = UInt16(EV_ADD | EV_ONESHOT)
    cambio.fflags = UInt32(NOTE_EXIT)
    if kevent(cola, &cambio, 1, nil, 0, nil) != 0 {
        // Pudo terminar entre la comprobación y el registro, o no se deja observar.
        return !existe()
    }
    var evento = kevent()
    var plazo = timespec(tv_sec: Int(tope), tv_nsec: 0)
    while true {
        let aviso = kevent(cola, nil, 0, &evento, 1, &plazo)
        if aviso > 0 { return true }
        if aviso == 0 { return !existe() }   // tope agotado
        if errno == EINTR { continue }
        return !existe()
    }
}

/// Espera a que se cumpla `condicion` con un plazo de reloj monotónico.
/// Devuelve `true` en cuanto se cumple y `false` si el plazo se agota.
@discardableResult
nonisolated func esperarConPlazo(
    cada intervalo: Duration = .milliseconds(10),
    plazo: Duration = .seconds(300),
    _ condicion: () async -> Bool
) async -> Bool {
    let fin = ContinuousClock.now + plazo
    while true {
        if await condicion() { return true }
        guard ContinuousClock.now < fin else { return false }
        do {
            try await Task.sleep(for: intervalo)
        } catch {
            return false
        }
    }
}
