//
//  BenchmarksTests.swift — `benchmark-ejecutar` (benchmark temporal con huella)
//
//  La fixture `benchmark_sin_confirmacion.json` es la respuesta REAL del
//  backend sin confirmación (solo lectura, capturada). El recorrido con
//  confirmación, con un doble del ejecutor, está en `CicloBenchmarkTests`.
//
import Foundation
import GestorModelosCore
import Testing

@Suite("Benchmark con confirmación por huella", .estadoDePruebaPropio)
struct BenchmarksTests {
    private static let huella = "bd73e03740707b2bb4764af15bfa1327f3a861d31b0c94e20b326b7db5342528"
    private static let firma = DatosFirmaBrida(
        fecha: "1970-01-01T00:00:00Z", nonce: "nonce-prueba-0001", valor: "Zg=="
    )

    private static let sobreEjecucion = """
    {
        "version_contrato": 1,
        "job_id": "b-01",
        "tipo": "benchmark",
        "estado": "ok",
        "progreso": {"hechos": 2, "total": 3, "unidad": "medidas"},
        "red": {"usa": false, "proveedores": [], "peticiones_estimadas": 0, "coste_conocido": null},
        "lee_llavero": false,
        "propagacion": {"automatizacion": null, "estado": "completada", "destinos": [], "iniciada_por_app": false},
        "cancelable": true,
        "efectos": ["carga temporal del modelo"],
        "confirmacion": {"requerida": true, "huella": "H", "confirmado": true},
        "benchmark": {"modelo": "inkling-2-mini", "motor": "mtplx", "medidas": ["memoria"]},
        "error": null
    }
    """

    @Test("La fixture real decodifica el sobre de error «confirmacion» sin inventar datos")
    func fixturaReal() throws {
        let respuesta = try Fixture.decodificar(RespuestaBenchmark.self, "benchmark_sin_confirmacion")
        #expect(respuesta.versionContrato.valor == 1)
        #expect(respuesta.jobId == nil)
        #expect(respuesta.tipo == "benchmark")
        #expect(respuesta.estado == "fallido")
        #expect(respuesta.progreso.hechos == nil && respuesta.progreso.total == nil && respuesta.progreso.unidad == nil)
        #expect(respuesta.red.usa == false)
        #expect(respuesta.red.proveedores.isEmpty)
        #expect(respuesta.red.peticionesEstimadas == 0)
        #expect(respuesta.red.costeConocido == "local: sin red ni coste de API")
        #expect(respuesta.leeLlavero == false)
        #expect(respuesta.propagacion.estado == .noAplica)
        #expect(respuesta.propagacion.iniciadaPorApp == false)
        #expect(respuesta.cancelable == false)
        #expect(respuesta.error == .fallo(codigo: "confirmacion", mensaje: "confirme la carga temporal del modelo y la medida antes de empezar"))
        let confirmacion = try #require(respuesta.confirmacion)
        #expect(confirmacion.requerida == true)
        #expect(confirmacion.huella == Self.huella)
        #expect(confirmacion.confirmado == false)
        #expect(respuesta.efectos?.count == 3)
        let benchmark = try #require(respuesta.benchmark)
        #expect(benchmark.modelo == "inkling-2-mini")
        #expect(benchmark.motor == "mtplx")
        #expect(benchmark.medidas == ["memoria"])
    }

    @Test("El stdin exacto de la entrada conserva claves ordenadas y omite lo vacío")
    func stdinExacto() throws {
        var entrada = EntradaBenchmark(modeloId: "inkling-2-mini", motor: "mtplx", medidas: ["memoria"])
        let exacto = #"{"medidas":["memoria"],"modelo_id":"inkling-2-mini","motor":"mtplx","version_contrato":1}"#
        #expect(String(decoding: try entrada.datosJSON(), as: UTF8.self) == exacto)

        // Sin medidas y sin confirmación: solo version_contrato, modelo_id y motor.
        entrada = EntradaBenchmark(modeloId: "inkling-2-mini", motor: "mtplx")
        #expect(String(decoding: try entrada.datosJSON(), as: UTF8.self) ==
            #"{"modelo_id":"inkling-2-mini","motor":"mtplx","version_contrato":1}"#)

        // Con confirmación: la huella entra entera con confirmado=true.
        entrada = EntradaBenchmark(modeloId: "inkling-2-mini", motor: "mtplx", medidas: ["memoria"],
                                  huella: "H", confirmado: true, firma: Self.firma)
        let esperado = #"{"confirmacion":{"confirmado":true,"firma":{"algoritmo":"ecdsa-p256-sha256","fecha":"1970-01-01T00:00:00Z","nonce":"nonce-prueba-0001","valor":"Zg=="},"huella":"H","requerida":true},"medidas":["memoria"],"modelo_id":"inkling-2-mini","motor":"mtplx","version_contrato":1}"#
        #expect(String(decoding: try entrada.datosJSON(), as: UTF8.self) == esperado)
    }

    @Test("Decodifica la ejecución aceptada por el backend")
    func ejecucionAceptada() throws {
        let respuesta = try JSONDecoder().decode(RespuestaBenchmark.self, from: Data(Self.sobreEjecucion.utf8))
        #expect(respuesta.estado == "ok" && respuesta.jobId == "b-01" && respuesta.cancelable == true)
        #expect(respuesta.confirmacion?.confirmado == true && respuesta.error == .ninguno)
    }

    @Test("La allowlist escerrada admite la forma exacta y rechaza variantes")
    func allowlist() throws {
        let orden = OrdenBackend(argv: ["benchmark-ejecutar", "--json-stdin"])
        #expect(orden == .benchmarkEjecutar)
        #expect(orden?.argumentos == ["benchmark-ejecutar", "--json-stdin"])
        #expect(orden?.usaStdinJSON == true)
        #expect(orden?.usaContratoComun == true)

        for argv in [
            ["benchmark-ejecutar"],
            ["benchmark-ejecutar", "--json"],
            ["benchmark-ejecutar", "--json-stdin", "--refrescar"],
            ["benchmark-ejecutar", "--json-stdin", "extra"],
            ["benchmark-ejecutar", "--json-stdin", "--json"],
            ["benchmark-ejecutar", "--otro-flag"],
        ] {
            #expect(OrdenBackend(argv: argv) == nil)
            #expect(OrdenBackend.esDenegada(argv) == false)
        }
    }
}
