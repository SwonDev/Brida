//
//  EstudioYBenchmarkTests.swift
//
//  Comprueba la lógica pura que sostiene la barra de acción del Estudio y la
//  jerarquía del benchmark: orientaciones de coste sin inventar medidas y
//  formatos compartidos entre cifras y eje. Ninguna prueba lanza una
//  generación ni un benchmark.
//

import Foundation
@testable import GestorModelos
import GestorModelosCore
import Testing

@Suite("Estudio: orientación de la barra de Generar", .estadoDePruebaPropio)
struct EstudioPulidoTests {
    @Test("El tiempo lleva prefijo de orientación y, por encima del minuto, no promete segundos sueltos")
    func textoDelTiempo() {
        for (segundos, texto) in [(0.3, "≈ 1 s"), (49.6, "≈ 50 s"), (59.7, "≈ 1 min"), (75, "≈ 1 min 15 s"), (373.2, "≈ 6 min 15 s"), (600, "≈ 10 min")] {
            #expect(PlanEstudio.textoTiempo(segundos) == texto)
        }
        #expect(PlanEstudio.textoTiempo(0) == nil)
    }

    @Test("La memoria orientativa usa el peso declarado y nunca inventa un dato")
    func memoriaSinPeso() {
        let seisGiB = 6 * 1024 * 1024 * 1024
        #expect(PlanEstudio.estimacionMemoria(bytesModelo: seisGiB) == "≈ 8 GB")
        // La cifra declarada por el backend manda sobre la fórmula local y se
        // suma a las LoRAs activas: la barra y la ficha del modelo coinciden.
        #expect(PlanEstudio.estimacionMemoria(bytesModelo: seisGiB, declarada: Int64(seisGiB)) == "≈ 6 GB")
        #expect(PlanEstudio.estimacionMemoria(bytesModelo: seisGiB, declarada: Int64(seisGiB),
                                              loras: [100 * 1024 * 1024])?.hasPrefix("≈ 6") == true)
        #expect(PlanEstudio.estimacionMemoria(bytesModelo: nil) == nil)
        // La barra y el guardia comparten fórmula: base + pesos + activaciones
        // por megapíxel + LoRAs, y crece con la resolución (caso cf38836d).
        let requisitos = try! JSONDecoder().decode(RequisitosMemoriaGenerar.self, from: Data("""
        {"memoria_base_bytes":8589934592,"memoria_pesos_bytes":2132625894,\
         "memoria_por_mpx_bytes":8589934592,"memoria_estimada_bytes":13086228480}
        """.utf8))
        let en512 = PlanEstudio.estimacionMemoria(requisitos: requisitos, bytesModelo: 2132625894,
                                                  loras: [94_724_000], ancho: 512, alto: 512)
        let en1024 = PlanEstudio.estimacionMemoria(requisitos: requisitos, bytesModelo: 2132625894,
                                                   loras: [94_724_000], ancho: 1024, alto: 1024)
        #expect(en512?.contains("12") == true)
        #expect(en1024 != en512)
        #expect(PlanEstudio.estimacionMemoria(bytesModelo: 0) == nil)
        #expect(PlanEstudio.ayudaEstimacion.contains("no se dice"))
    }
}

@Suite("Benchmark: cabecera de resultado y eje compacto", .estadoDePruebaPropio)
struct BenchmarkTests {
    private func ejecucion(fecha: String) throws -> EjecucionBenchmark {
        let json = "{\"fecha\":\"\(fecha)\"}"
        return try JSONDecoder().decode(EjecucionBenchmark.self, from: Data(json.utf8))
    }

    @Test("La fecha del resultado usa el formateador común dd/mm/aa hh:mm")
    func fechaResultado() throws {
        let ejecucion = try ejecucion(fecha: "2026-12-01 14:50:32")
        #expect(VistaBenchmarks.fechaResultado(ejecucion, locale: Locale(identifier: "es")) == "01/12/26 14:50")
    }

    @Test("Cifras y eje comparten el mismo formato compacto")
    func ejeCompacto() {
        #expect(VistaBenchmarks.compacto(39_371.4, locale: Locale(identifier: "es")) == "39,4 K")
        #expect(VistaBenchmarks.compacto(60_000, locale: Locale(identifier: "es")) == "60 K")
        #expect(VistaBenchmarks.compacto(1_048_576, locale: Locale(identifier: "es")) == "1 M")
    }
}
