import Foundation
import GestorModelosCore
@testable import GestorModelos
import Testing

@Suite("Espera segura de la cola del endpoint", .estadoDePruebaPropio)
struct ServicioPruebaEndpointHarnessTests {
    @Test("La prueba real del endpoint se ejecuta solo con una marca explícita")
    func pruebaEndpointRealOptIn() async throws {
        guard ProcessInfo.processInfo.environment["BRIDA_PROBAR_ENDPOINT_REAL"] == "1" else { return }
        let endpoint = ProcessInfo.processInfo.environment["BRIDA_ENDPOINT_PRUEBA_REAL"] ?? "http://127.0.0.1:8792/v1"
        let modelo = ModeloSnapshot(
            idBackend: "inkling-2-mini", nombre: "Inkling 2 Mini",
            motor: "mlx", servidorPropio: false, activo: true, trabajando: true,
            ramGib: 12, usuarios: [], contexto: nil, vision: false,
            opcionesContexto: [], razonamiento: nil, razonamientoForzar: false,
            nivelesRazonamiento: [], motores: ["mlx"], motorElegido: "mlx", tokS: nil
        )

        let resultado = try await ServicioPruebaEndpointHarness.probar(endpoint: endpoint, modelo: modelo)
        #expect(resultado.herramienta == "brida_validar_endpoint")
        #expect(resultado.ejecutadaEnMemoria)
    }

    @Test("Consulta de nuevo y continúa solo cuando el endpoint queda libre")
    func esperaHastaColaLibre() async throws {
        let cola = SecuenciaCola([3, 1, 0])
        let pausas = RegistroPausas()

        try await ServicioPruebaEndpointHarness.esperarColaVacia(
            esperaMaxima: 30,
            intervaloConsulta: 10,
            obtenerEnVuelo: { await cola.siguiente() },
            dormir: { segundos in await pausas.agregar(segundos) }
        )

        #expect(await cola.consultas() == 3)
        #expect(await pausas.valores() == [10, 10])
    }

    @Test("Corta al vencer el plazo sin volver a pedir ni esperar")
    func cortaTrasPlazo() async throws {
        let cola = SecuenciaCola([2])
        let pausas = RegistroPausas()

        var errorObservado: ErrorPruebaEndpointHarness?
        do {
            try await ServicioPruebaEndpointHarness.esperarColaVacia(
                esperaMaxima: 0,
                intervaloConsulta: 10,
                obtenerEnVuelo: { await cola.siguiente() },
                dormir: { segundos in await pausas.agregar(segundos) }
            )
        } catch let error as ErrorPruebaEndpointHarness { errorObservado = error }

        #expect(errorObservado == .colaAgotada(2))
        #expect(await cola.consultas() == 1)
        #expect(await pausas.valores().isEmpty)
    }

    @Test("Rechaza un recuento de cola inválido")
    func rechazaRecuentoNegativo() async throws {
        var errorObservado: ErrorPruebaEndpointHarness?
        do {
            try await ServicioPruebaEndpointHarness.esperarColaVacia(
                esperaMaxima: 30,
                intervaloConsulta: 10,
                obtenerEnVuelo: { -1 },
                dormir: { _ in }
            )
        } catch let error as ErrorPruebaEndpointHarness { errorObservado = error }
        #expect(errorObservado == .estadoNoConfirmado)
    }
}

private actor SecuenciaCola {
    private var valores: [Int]
    private var cantidadConsultas = 0

    init(_ valores: [Int]) { self.valores = valores }

    func siguiente() -> Int {
        cantidadConsultas += 1
        return valores.isEmpty ? 0 : valores.removeFirst()
    }

    func consultas() -> Int { cantidadConsultas }
}

private actor RegistroPausas {
    private var esperas: [TimeInterval] = []

    func agregar(_ segundos: TimeInterval) { esperas.append(segundos) }
    func valores() -> [TimeInterval] { esperas }
}
