//
//  TerminacionForzadaTests.swift — terminación forzada sin esperas por tiempo
//
//  La coordinación se hace con marcadores que escribe el propio hijo y con la
//  señal de terminación del runner; el plazo del runner se dispara a mano con un
//  reloj manual cuando la prueba quiere vencerlo.
//
//  Lo que NO se mide con reloj de pared: bajo carga de la suite completa el
//  ejecutor cooperativo se queda sin hilos durante decenas de segundos (medido:
//  63 s en la suite completa; 24 s con el ejecutor saturado a mano) y el plazo
//  real se vencía antes de que la cancelación llegara a escalar a SIGKILL. La
//  prueba veía entonces `tiempoAgotado` donde debía ver `cancelado`.
//

import Foundation
import GestorModelosCore
import Testing
#if canImport(Darwin)
import Darwin
#endif

/// Techo de seguridad de las esperas: muy por encima de cualquier parón medido
/// del ejecutor cooperativo, y muy por debajo del techo propio del doble (300 s).
private let techoEspera = Duration.seconds(180)

@Suite("Terminación forzada", .serialized, .estadoDePruebaPropio)
struct TerminacionForzadaTests {
    @Test("Plazo con hijo que ignora SIGTERM: SIGKILL y proceso finalizado")
    func plazoConHijoSordo() async throws {
        // Reloj manual: el plazo NO puede vencer antes de que el hijo haya
        // instalado SIG_IGN y escrito su marcador.
        let doble = try DobleBackend(
            modo: "ignorar_sigterm", retardo: 300,
            limiteTiempo: .seconds(30), relojManual: true
        )
        defer { doble.limpiar() }
        let runner = BackendProcessRunner(configuracion: doble.configuracion)
        // `Task.detached`: el target de pruebas aísla en MainActor por defecto
        // (Package.swift). Con `Task {}` el arranque del doble hereda el
        // MainActor y, con la suite cargada, puede no llegar antes del techo de
        // la barrera; desacoplado no compite con el actor principal.
        let tarea = Task.detached { try await runner.ejecutar(.estadoApp) }
        // Nunca queda un hijo vivo al salir, ni siquiera si la barrera falla.
        defer { tarea.cancel() }
        try #require(await esperarArranque(doble))
        #expect(doble.fueLanzado())
        let inicioEscalada = ContinuousClock.now
        await doble.reloj.disparar()
        await #expect(throws: RunnerError.tiempoAgotado) { try await tarea.value }
        #expect(estadoDelHijo(doble) == .terminado)
        // El hijo solo puede morir por el SIGKILL del runner: su techo propio
        // (300 s) queda muy por encima de este guardián, que no añade espera.
        #expect(ContinuousClock.now - inicioEscalada < .seconds(250))
    }

    @Test("Cancelación con hijo que ignora SIGTERM: escalada y proceso finalizado")
    func cancelacionConHijoSordo() async throws {
        // El plazo real es solo la red de seguridad: si la cancelación no
        // escala, el plazo vence antes que el techo del doble y la prueba falla
        // con `tiempoAgotado` en lugar de pasar en falso.
        let doble = try DobleBackend(modo: "ignorar_sigterm", retardo: 300,
                                     limiteTiempo: .seconds(180))
        defer { doble.limpiar() }
        let runner = BackendProcessRunner(configuracion: doble.configuracion)
        // `Task.detached`: el target de pruebas aísla en MainActor por defecto
        // (Package.swift). Con `Task {}` el arranque del doble hereda el
        // MainActor y, con la suite cargada, puede no llegar antes del techo de
        // la barrera; desacoplado no compite con el actor principal.
        let tarea = Task.detached { try await runner.ejecutar(.estadoApp) }
        defer { tarea.cancel() }
        // Barrera explícita: el hijo ya instaló SIG_IGN antes de escribir el marcador.
        try #require(await esperarArranque(doble))
        #expect(doble.fueLanzado())
        tarea.cancel()
        await #expect(throws: RunnerError.cancelado) { try await tarea.value }
        #expect(estadoDelHijo(doble) == .terminado)
    }

    @Test("Tarea ya cancelada: nunca se lanza el backend")
    func canceladaAntesDeLanzar() async throws {
        let doble = try DobleBackend(limiteTiempo: .seconds(30))
        defer { doble.limpiar() }
        let runner = BackendProcessRunner(configuracion: doble.configuracion)
        let puerta = Puerta()
        // Desacoplada por el mismo motivo: esperar la puerta en el MainActor
        // retrasaría el arranque del runner bajo carga.
        let tarea = Task.detached {
            await puerta.esperar()
            return try await runner.ejecutar(.estadoApp)
        }
        // Cancelar ANTES de abrir la puerta: no dependemos de cuándo se programe la tarea.
        tarea.cancel()
        await puerta.abrir()
        await #expect(throws: RunnerError.cancelado) { try await tarea.value }
        #expect(doble.fueLanzado() == false)
    }

    @Test("Presupuesto agregado puro: cada flujo bajo el límite, el total lo excede")
    func presupuestoAgregado() async throws {
        // 2 × 1.200 = 2.400 > 1.500; cada archivo (1.200) queda bajo el límite.
        let doble = try DobleBackend(
            modo: "salida_combinada", bytes: 2_400, retardo: 300,
            limiteTiempo: .seconds(180), limiteBytes: 1_500
        )
        defer { doble.limpiar() }
        let runner = BackendProcessRunner(configuracion: doble.configuracion)
        await #expect(throws: RunnerError.salidaExcesiva) { try await runner.ejecutar(.estadoApp) }
        // El hijo se quedó vivo tras escribir: solo pudo morir por el vigilante.
        #expect(estadoDelHijo(doble) == .terminado)
    }
}

/// Estado del proceso hijo según el PID que él mismo escribió al arrancar.
private enum EstadoHijo: Sendable, Equatable {
    case vivo
    case terminado
    /// El marcador no se pudo leer: no es «muerto», es un dato que falta.
    case sinDato
}

/// Barrera de arranque: espera a que el hijo escriba su PID en el marcador.
///
/// Sondea en un hilo propio, fuera del ejecutor cooperativo, para no competir
/// por los hilos que el arranque del runner necesita bajo carga. El techo es de
/// seguridad: si se alcanza, la prueba falla de forma explícita en vez de
/// quedarse colgada.
private func esperarArranque(_ doble: DobleBackend, techo: Duration = techoEspera) async -> Bool {
    let ruta = doble.marcador + ".iniciado"
    return await withCheckedContinuation { continuacion in
        DispatchQueue.global(qos: .userInitiated).async {
            let reloj = ContinuousClock()
            let limite = reloj.now.advanced(by: techo)
            var pid = leerPID(ruta)
            while pid == nil, reloj.now < limite {
                usleep(5_000)
                pid = leerPID(ruta)
            }
            continuacion.resume(returning: pid != nil)
        }
    }
}

private func estadoDelHijo(_ doble: DobleBackend) -> EstadoHijo {
    guard let pid = leerPID(doble.marcador + ".iniciado") else { return .sinDato }
    return kill(pid, 0) == 0 ? .vivo : .terminado
}

/// PID del marcador de arranque; `nil` mientras el hijo aún no lo haya escrito.
private nonisolated func leerPID(_ ruta: String) -> Int32? {
    guard let texto = try? String(contentsOf: URL(fileURLWithPath: ruta), encoding: .utf8) else {
        return nil
    }
    return Int32(texto.trimmingCharacters(in: .whitespacesAndNewlines))
}

/// Barrera asíncrida de un solo uso para la prueba de cancelación previa.
private actor Puerta {
    private var continuaciones: [CheckedContinuation<Void, Never>] = []
    private var abierta = false

    func esperar() async {
        if abierta { return }
        await withCheckedContinuation { continuaciones.append($0) }
    }

    func abrir() {
        abierta = true
        let pendientes = continuaciones
        continuaciones.removeAll()
        for continuacion in pendientes { continuacion.resume() }
    }
}
