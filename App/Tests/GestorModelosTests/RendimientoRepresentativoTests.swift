//
//  RendimientoRepresentativoTests — la vista solo proyecta `ResumenModelo`
//
//  La regla de rendimiento vive en Core (FuenteUnicaRealTests). Aquí se fija
//  que Visual/Rendimiento ordena y marca «más rápido» sobre esa fuente, sin
//  medianas propias, y que las medidas publicadas se descodifican.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Rendimiento sobre la fuente única", .estadoDePruebaPropio)
struct RendimientoRepresentativoTests {
    private func inkling() throws -> ModeloSnapshot {
        let estado = try Fixture.decodificar(RespuestaEstadoApp.self, "real_estado_app")
        return try #require(estado.modelos.first { $0.id == "inkling-2-mini" })
    }

    private func medidas(_ motores: [(String, Double)]) throws -> RespuestaMedidas {
        let cuerpo = motores.map { motor, tok in
            #""\#(motor)":{"benchmark":{"fecha":"2026-11-27 11:50:44","modelo":"inkling-2-mini","motor":"\#(motor)","version_motor":"1.0","estado":"ok","tipo":"benchmark","pasadas":3,"tok_s_mediana":\#(tok)}}"#
        }.joined(separator: ",")
        return try JSONDecoder().decode(RespuestaMedidas.self, from: Data(#"{"inkling-2-mini":{\#(cuerpo)}}"#.utf8))
    }

    @Test("El JSON de medidas publicadas se descodifica y prioriza benchmark")
    func descodificarMedidasPublicadas() throws {
        let json = #"{"inkling-2-mini":{"mtplx":{"benchmark":{"fecha":"2026-11-27 11:50:44","modelo":"inkling-2-mini","motor":"mtplx","version_motor":"2.13.2","estado":"ok","tipo":"benchmark","pasadas":3,"tok_s_mediana":94.85,"completion_tokens_mediana":1922},"humo":{"fecha":"2026-11-26 10:43:47","modelo":"inkling-2-mini","motor":"mtplx","estado":"ok","tipo":"humo","tok_s_mediana":29.2}}}}"#.data(using: .utf8)!
        let respuesta = try JSONDecoder().decode(RespuestaMedidas.self, from: json)
        #expect(respuesta.benchmark(modelo: "inkling-2-mini", motor: "mtplx")?.tokSMediana == 94.85)
        #expect(respuesta.medidas(modelo: "inkling-2-mini").count == 2)
        #expect(OrdenBackend.medidas.argumentos == ["medidas", "--json"])
        #expect(OrdenBackend.medidas.usaContratoComun == false)
    }

    @Test("La salida real de medidas da 94,5 tok/s publicados aunque haya pruebas más rápidas")
    func salidaRealDeMedidasInkling() throws {
        let datos = try Fixture.datos("medidas_real_inkling")
        let respuesta = try JSONDecoder().decode(RespuestaMedidas.self, from: datos)
        let benchmark = try #require(respuesta.benchmark(modelo: "inkling-2-mini", motor: "mtplx"))
        #expect(benchmark.tokSMediana == 94.52)
        #expect(benchmark.versionMotor == "2.13.3")
        #expect(benchmark.ttftVisibleMedianaS == 15.04)

        let prueba = MedicionPrueba(fecha: "2026-11-24 10:00:00", motor: "mtplx", modelo: "inkling-2-mini",
                                    estado: "ok", tokS: 120, detalle: "generó 512 tokens")
        let resumen = ResumenModelo.construir(modelo: try inkling(), medidas: respuesta, pruebas: [prueba])
        let comparativa = Rendimiento.comparativa(resumen)
        #expect(comparativa.first?.tokS == 94.52)
        #expect(comparativa.allSatisfy { $0.tokS != 120 })
        #expect(resumen.orientativo?.tokS == 120)
    }

    @Test("Más rápido solo se marca con dos o más benchmarks publicados")
    func masRapidoSoloEntreBenchmarks() throws {
        let modelo = try inkling()
        let motor = try #require(modelo.motorElegido ?? modelo.motor)
        let otro = motor == "atomic" ? "mlx-serve" : "atomic"

        let varios = ResumenModelo.construir(
            modelo: modelo, medidas: try medidas([(motor, 94.52), (otro, 85)]), pruebas: [])
        let comparativa = Rendimiento.comparativa(varios)
        #expect(comparativa.map(\.motor) == [motor, otro])
        #expect(Rendimiento.esMasRapido(comparativa[0], en: comparativa))
        #expect(!Rendimiento.esMasRapido(comparativa[1], en: comparativa))

        let uno = ResumenModelo.construir(modelo: modelo, medidas: try medidas([(motor, 94.52)]), pruebas: [])
        let soloUno = Rendimiento.comparativa(uno)
        #expect(soloUno.count == 1)
        #expect(!Rendimiento.esMasRapido(soloUno[0], en: soloUno))

        let ninguno = ResumenModelo.construir(modelo: modelo, medidas: nil, pruebas: [])
        #expect(Rendimiento.comparativa(ninguno).isEmpty)
    }
}
