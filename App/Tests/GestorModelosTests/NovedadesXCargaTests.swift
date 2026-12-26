//
//  NovedadesXCargaTests.swift — regresión de «Lo que se comenta»
//
//  El defecto real: la vista nacía en `cargando = true` y `cargar()` empezaba
//  con `guard !cargando`, así que la primera lectura nunca entraba: el botón
//  quedaba deshabilitado y el esqueleto, permanente, sin forma de reintentar.
//  Estas pruebas fijan el contrato del almacén: el estado inicial no bloquea,
//  la primera lectura entra, el fallo explica y permite reintentar, el vacío no
//  se confunde con error, el estado del backend se conserva tal cual y la
//  guardia sigue impidiendo dos lecturas solapadas. Nunca ejecutan
//  `modelos-control`: el ejecutor devuelve la fixture real.
//

import Foundation
@testable import GestorModelos
import GestorModelosCore
import Testing

// MARK: - Dobles

private actor IntentosNovedadesX {
    private(set) var intentos = 0

    func siguiente() -> Int {
        intentos += 1
        return intentos
    }
}

/// Falla la primera lectura y responde con la fixture real a partir de la segunda.
private nonisolated struct EjecutorNovedadesXFallaPrimera: EjecutorBackend, Sendable {
    let intentos: IntentosNovedadesX

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        if await intentos.siguiente() == 1 { throw RunnerError.procesoNoDisponible }
        return try respuestaFixture(orden, "novedades_x").get()
    }
}

/// Retiene la lectura hasta que la prueba la libera, para provocar solapamiento.
private actor CompuertaNovedadesX {
    private var continuacion: CheckedContinuation<Void, Never>?
    private(set) var intentos = 0
    private(set) var esperando = false

    func entrar() async {
        intentos += 1
        esperando = true
        await withCheckedContinuation { continuacion = $0 }
        esperando = false
    }

    func soltar() {
        continuacion?.resume()
        continuacion = nil
    }
}

private nonisolated struct EjecutorNovedadesXConCompuerta: EjecutorBackend, Sendable {
    let compuerta: CompuertaNovedadesX

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        await compuerta.entrar()
        return try respuestaFixture(orden, "novedades_x").get()
    }
}

// MARK: - Pruebas

@Suite("Recomendados · Lo que se comenta", .estadoDePruebaPropio)
struct NovedadesXCargaTests {
    private static func cliente(_ nombreFixture: String) -> BackendCliente {
        BackendCliente(ejecutor: EjecutorDescargas(registro: RegistroDescargas(), responder: { orden in
            respuestaFixture(orden, nombreFixture)
        }))
    }

    private static func cliente(datos: Data) -> BackendCliente {
        BackendCliente(ejecutor: EjecutorDoble { orden in
            .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos))
        })
    }

    /// Espera acotada: nunca deja la prueba colgada si el doble no arranca.
    private static func esperarHasta(_ condicion: @Sendable () async -> Bool) async {
        _ = await esperarConPlazo { await condicion() }
    }

    @Test("La primera lectura entra: el estado inicial no bloquea cargar()")
    @MainActor
    func primeraLectura() async throws {
        let almacen = AlmacenNovedadesX(cliente: Self.cliente("novedades_x"))

        #expect(almacen.fase == .inicial)
        #expect(almacen.cargando == false)
        #expect(almacen.respuesta == nil)

        await almacen.cargar()

        #expect(almacen.cargando == false)
        #expect(almacen.fase == .listo)
        #expect(almacen.respuesta?.items.count == 166)
    }

    @Test("Sin el programa que lee X no hay error: se explica con la frase del servicio")
    @MainActor
    func sinLector() async throws {
        let almacen = AlmacenNovedadesX(cliente: BackendCliente(ejecutor: SinLectorDeX()))
        await almacen.cargar()
        #expect(almacen.fase == .sinLector(SinLectorDeX.mensaje))
    }

    @Test("Un fallo se explica y el reintento vuelve a leer")
    @MainActor
    func reintentoTrasFallo() async {
        let intentos = IntentosNovedadesX()
        let almacen = AlmacenNovedadesX(
            cliente: BackendCliente(ejecutor: EjecutorNovedadesXFallaPrimera(intentos: intentos)))

        await almacen.cargar()
        #expect(almacen.cargando == false)
        guard case let .error(motivo) = almacen.fase else {
            Issue.record("un fallo de transporte debe quedar en fase de error")
            return
        }
        #expect(!motivo.isEmpty)
        #expect(almacen.respuesta == nil)

        await almacen.cargar()
        #expect(almacen.cargando == false)
        #expect(almacen.fase == .listo)
        #expect(almacen.respuesta?.items.count == 166)
        #expect(await intentos.intentos == 2)
    }

    @Test("Dos lecturas solapadas: la guardia sigue impidiendo la segunda")
    @MainActor
    func sinLecturasSolapadas() async {
        let compuerta = CompuertaNovedadesX()
        let almacen = AlmacenNovedadesX(
            cliente: BackendCliente(ejecutor: EjecutorNovedadesXConCompuerta(compuerta: compuerta)))

        let primera = Task { await almacen.cargar() }
        await Self.esperarHasta { await compuerta.esperando }
        #expect(almacen.cargando)

        // Entra y sale sin leer: ya hay una lectura en vuelo.
        await almacen.cargar()
        #expect(await compuerta.intentos == 1)

        await compuerta.soltar()
        await primera.value

        #expect(almacen.fase == .listo)
        #expect(almacen.cargando == false)
    }

    @Test("Sin comentarios se dice vacío, no error")
    @MainActor
    func vacio() async throws {
        var objeto = try Fixture.objeto("novedades_x")
        objeto["estado"] = "ok"
        objeto["items"] = []
        let almacen = AlmacenNovedadesX(cliente: Self.cliente(datos: try Fixture.datos(objeto)))

        await almacen.cargar()

        #expect(almacen.fase == .vacio)
        #expect(almacen.respuesta?.items.isEmpty == true)
    }

    @Test("Si X no está disponible se conserva la causa del backend")
    @MainActor
    func noDisponible() async throws {
        var objeto = try Fixture.objeto("novedades_x")
        objeto["estado"] = "requiere_sesion"
        objeto["items"] = []
        objeto["error"] = NSNull()
        objeto["errores"] = ["la sesión de X ha caducado"]
        let almacen = AlmacenNovedadesX(cliente: Self.cliente(datos: try Fixture.datos(objeto)))

        await almacen.cargar()

        #expect(almacen.fase == .error("requiere_sesion — la sesión de X ha caducado"))
        #expect(almacen.respuesta?.estado == "requiere_sesion")
    }
}
