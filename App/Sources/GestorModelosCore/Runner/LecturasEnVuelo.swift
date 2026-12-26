//
//  LecturasEnVuelo.swift — dos pantallas que piden lo mismo a la vez esperan a la misma respuesta
//
//  Cada consulta al servicio es un proceso. Al abrir una sección, sus paneles pedían hasta cuatro veces el mismo
//  catálogo en el mismo instante. Solo se comparten las lecturas de la lista de abajo, sin entrada, y solo con quien
//  llega cuando acaba de empezar: una respuesta que se pidió antes no puede contar un cambio que vino después. Por lo
//  mismo, cualquier otra orden corta la espera compartida: la lectura que se pida detrás es nueva.
//

import Foundation

actor LecturasEnVuelo: EjecutorBackend {
    /// Cuánto hace, como mucho, que empezó la lectura a la que se suma otra.
    static let ventana: Duration = .milliseconds(250)

    private struct Vuelo {
        let ficha: UInt64
        let empezo: ContinuousClock.Instant
        let tarea: Task<RespuestaRunner, any Error>
        var interesados: Int
    }

    private let ejecutor: any EjecutorBackend
    private var vuelos: [[String]: Vuelo] = [:]
    private var ultimaFicha: UInt64 = 0

    private let ventana: Duration

    init(_ ejecutor: any EjecutorBackend, ventana: Duration = LecturasEnVuelo.ventana) {
        self.ejecutor = ejecutor
        self.ventana = ventana
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        // El inventario de la gestión lleva entrada y no se comparte, pero solo mira: lo que ya se está leyendo sigue valiendo.
        if case .gestion(.inventario) = orden { return try await ejecutor.ejecutar(orden, jsonStdin: jsonStdin) }
        guard jsonStdin == nil, orden.esLecturaCompartible else {
            vuelos.removeAll()
            defer { vuelos.removeAll() }
            return try await ejecutor.ejecutar(orden, jsonStdin: jsonStdin)
        }
        let clave = orden.argumentos
        let tarea: Task<RespuestaRunner, any Error>
        let ficha: UInt64
        if var vuelo = vuelos[clave], vuelo.empezo.duration(to: .now) < ventana {
            vuelo.interesados += 1
            vuelos[clave] = vuelo
            (tarea, ficha) = (vuelo.tarea, vuelo.ficha)
        } else {
            ultimaFicha += 1
            ficha = ultimaFicha
            tarea = Task { [ejecutor] in try await ejecutor.ejecutar(orden, jsonStdin: nil) }
            vuelos[clave] = Vuelo(ficha: ficha, empezo: .now, tarea: tarea, interesados: 1)
        }
        defer { if vuelos[clave]?.ficha == ficha { vuelos[clave] = nil } }
        let respuesta = try await withTaskCancellationHandler {
            try await tarea.value
        } onCancel: {
            Task { await self.abandonar(clave, ficha: ficha, tarea) }
        }
        if Task.isCancelled { throw RunnerError.cancelado }
        return respuesta
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?,
                  alProgreso: (@Sendable (ProgresoBackend) -> Void)?) async throws -> RespuestaRunner {
        guard alProgreso != nil else { return try await ejecutar(orden, jsonStdin: jsonStdin) }
        vuelos.removeAll()
        defer { vuelos.removeAll() }
        return try await ejecutor.ejecutar(orden, jsonStdin: jsonStdin, alProgreso: alProgreso)
    }

    /// Cuántos esperan ahora mismo la misma respuesta.
    func interesados(en orden: OrdenBackend) -> Int { vuelos[orden.argumentos]?.interesados ?? 0 }

    /// El proceso solo se corta cuando ya no lo espera nadie. Si el vuelo ya no está en la lista, otra orden lo sacó y
    /// quien quede esperándolo lo termina.
    private func abandonar(_ clave: [String], ficha: UInt64, _ tarea: Task<RespuestaRunner, any Error>) {
        guard var vuelo = vuelos[clave], vuelo.ficha == ficha else { return }
        vuelo.interesados -= 1
        if vuelo.interesados > 0 {
            vuelos[clave] = vuelo
        } else {
            vuelos[clave] = nil
            tarea.cancel()
        }
    }
}

extension OrdenBackend {
    /// Lecturas sin efectos y sin entrada que piden varias pantallas.
    var esLecturaCompartible: Bool {
        switch self {
        case .estadoApp, .motores, .harnesses, .actividad, .medidas, .benchmarkMultimedia, .recomendaciones,
             .catalogoRecomendados, .uso, .usoRango, .perfiles, .retencion, .prometheusEstado, .descargas, .almacenamiento,
             .cuentas, .capacidad, .generarRecursos, .actualizaciones, .actualizacionesElementoElementos,
             .actualizacionesElementoPolitica, .basePiezas, .puertos, .redLocalEstado, .perfilesRendimiento,
             .conversaciones, .espacioRetenido, .historialOperaciones, .documentosListar, .artefactosEstado,
             .modeloEjecucionListar, .vlmServicioEstado, .inventarioManifiesto:
            true
        default: false
        }
    }
}
