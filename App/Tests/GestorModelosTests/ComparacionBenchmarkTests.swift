//
//  ComparacionBenchmarkTests.swift — comparabilidad y exportación local
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Comparabilidad y exportación de benchmarks", .estadoDePruebaPropio)
@MainActor
struct ComparacionBenchmarkTests {
    private func historial() throws -> RespuestaHistorialBenchmark {
        let datos = try #require(SemillaCapturaBarra.comparacionBenchmark.data(using: .utf8))
        return try JSONDecoder().decode(RespuestaHistorialBenchmark.self, from: datos)
    }

    private func ejecuciones(_ ids: [String]) throws -> [EjecucionBenchmark] {
        let todas = try historial().ejecuciones
        return ids.compactMap { id in todas.first { $0.jobId == id } }
    }

    @Test("Dos medidas con la misma métrica y condiciones son comparables")
    func parCompatible() throws {
        let resultado = ResultadoComparacion.evaluar(try ejecuciones(["b16-p4b-a", "b16-p4b-b"]))
        #expect(resultado.comparable)
        #expect(resultado.etiqueta == "Par comparable")
        #expect(resultado.metrica?.clave == "prefill_tok_s")
        #expect(resultado.metrica?.unidad == "tok/s")
        #expect(resultado.razones.isEmpty)
        #expect(resultado.campos.contains { $0.nombre == "Versión del motor" && $0.coincide })
    }

    @Test("Cada condición distinta se explica y bloquea la comparación")
    func parIncompatible() throws {
        let resultado = ResultadoComparacion.evaluar(try ejecuciones(["b16-p4b-a", "b16-p4b-c"]))
        #expect(!resultado.comparable)
        #expect(resultado.etiqueta == "Par no comparable")
        // Cada diferencia vive en su fila: cambia o falta el dato; no hay resumen aparte.
        #expect(resultado.razones.isEmpty)
        let marcadas = resultado.variablesCambiadas + resultado.variablesSinDato
        for variable in ["Perfil", "Tamaño de contexto", "Caché", "Longitudes del texto"] {
            #expect(marcadas.contains(variable))
        }
    }

    @Test("Tres ejecuciones se comparan con un valor por ejecución y marcan las variables")
    func tresEjecuciones() throws {
        let todas = try historial().ejecuciones
        let resultado = ResultadoComparacion.evaluar(Array(todas.prefix(3)))
        #expect(resultado.numeroEjecuciones == 3)
        #expect(resultado.campos.allSatisfy { $0.valores.count == 3 })
        #expect(resultado.campos.contains { $0.nombre == "Perfil" })
        #expect(resultado.etiqueta.contains("3 ejecuciones"))
        // Las diferencias se marcan por fila; no se repiten en un resumen.
        #expect(!resultado.razones.contains { $0.contains("Cambian ") || $0.contains("Faltan datos") })
    }

    @Test("El hardware y la concurrencia viajan en la tarjeta y en la exportación")
    func hardwareExportado() throws {
        var objeto = try #require(try JSONSerialization.jsonObject(
            with: Data(SemillaCapturaBarra.comparacionBenchmark.utf8)) as? [String: Any])
        var crudas = try #require(objeto["ejecuciones"] as? [[String: Any]])
        crudas[0]["chip"] = "Apple M4 Max"
        crudas[0]["ram_gib"] = 128.0
        crudas[0]["macos"] = "15.6"
        crudas[0]["concurrente"] = true
        objeto["ejecuciones"] = crudas
        let datos = try JSONSerialization.data(withJSONObject: objeto)
        let historial = try JSONDecoder().decode(RespuestaHistorialBenchmark.self, from: datos)
        let ejecucion = try #require(historial.ejecuciones.first)
        let tarjeta = DatosTarjetaBenchmark(ejecucion: ejecucion)
        #expect(tarjeta.chip == "Apple M4 Max")
        #expect(tarjeta.ramGib == 128.0)
        #expect(tarjeta.macos == "15.6")
        #expect(tarjeta.concurrente == true)
        let json = try ExportacionBenchmark.json([ejecucion], fecha: "2026-11-30T12:00:00Z")
        #expect(json.contains("Apple M4 Max"))
        #expect(json.contains("\"ram_gib\""))
        #expect(ExportacionBenchmark.csv([ejecucion]).contains("Apple M4 Max"))
    }

    @Test("Un campo ausente se nombra, nunca se completa por inferencia")
    func campoAusente() throws {
        var objeto = try #require(try JSONSerialization.jsonObject(
            with: Data(SemillaCapturaBarra.comparacionBenchmark.utf8)) as? [String: Any])
        var ejecucionesCrudas = try #require(objeto["ejecuciones"] as? [[String: Any]])
        ejecucionesCrudas[1]["version"] = NSNull()
        objeto["ejecuciones"] = ejecucionesCrudas
        let datos = try JSONSerialization.data(withJSONObject: objeto)
        let historial = try JSONDecoder().decode(RespuestaHistorialBenchmark.self, from: datos)
        let resultado = ResultadoComparacion.evaluar(Array(historial.ejecuciones.prefix(2)))
        #expect(!resultado.comparable)
        #expect(resultado.variablesSinDato.contains("Versión del motor"))
        #expect(resultado.campos.first { $0.nombre == "Versión del motor" }?.valorB == "Sin dato")
    }

    @Test("La medición real con un solo resultado terminado no se presenta como par")
    func historialReal() throws {
        let respuesta = try Fixture.decodificar(RespuestaHistorialBenchmark.self, "historial_real")
        let resultado = ResultadoComparacion.evaluar(respuesta.ejecuciones)
        #expect(!resultado.comparable)
        #expect(!resultado.razones.isEmpty)
    }

    @Test("La proyección para la tarjeta conserva métricas y procedencia de `benchmark-ejecutar`")
    func tarjetaCompartible() throws {
        let ejecucion = try #require(ejecuciones(["b16-p4b-a"]).first)
        let datos = DatosTarjetaBenchmark(ejecucion: ejecucion)
        #expect(datos.id == ejecucion.jobId)
        #expect(datos.modelo == ejecucion.modelo)
        #expect(datos.versionMotor == ejecucion.version)
        #expect(datos.revision == ejecucion.revision)
        #expect(datos.contexto == ejecucion.contexto)
        #expect(datos.metricas == [MetricaTarjetaBenchmark(
            id: "prefill_tok_s", titulo: "Lectura del texto", valor: 39371.4, unidad: "tok/s"
        )])
        #expect(VistaBenchmarks.valorMetricas(ejecucion, clave: "ttft") == "No medido")
    }

    @Test("Una medida que no se pidió aparece como no aplicable")
    func metricaNoSolicitada() throws {
        var objeto = try #require(try JSONSerialization.jsonObject(
            with: Data(SemillaCapturaBarra.comparacionBenchmark.utf8)) as? [String: Any])
        var crudas = try #require(objeto["ejecuciones"] as? [[String: Any]])
        crudas[0]["medidas_pedidas"] = ["prefill"]
        objeto["ejecuciones"] = crudas
        let datos = try JSONSerialization.data(withJSONObject: objeto)
        let historial = try JSONDecoder().decode(RespuestaHistorialBenchmark.self, from: datos)
        let ejecucion = try #require(historial.ejecuciones.first)
        #expect(VistaBenchmarks.valorMetricas(ejecucion, clave: "ttft") == "No aplicable")
    }

    @Test("El JSON conserva procedencia, esquema y definiciones sin secretos ni rutas")
    func exportacionJSON() throws {
        let texto = try ExportacionBenchmark.json(try ejecuciones(["b16-p4b-a", "b16-p4b-b"]),
                                                  fecha: "2026-11-25T09:00:00Z")
        #expect(texto.contains("\"esquema\" : 1") || texto.contains("\"esquema\":1"))
        #expect(texto.contains("Brida"))
        #expect(texto.contains("tok/s"))
        #expect(texto.contains("Lectura del texto"))
        #expect(!texto.contains("/Users/"))
        #expect(!texto.contains("token="))
        #expect(!texto.contains("Bearer"))
        #expect(!texto.contains("prompt_usuario"))
        #expect(texto.utf8.count > 0)
    }

    @Test("El CSV lleva cabecera, unidad por campo y una fila por métrica")
    func exportacionCSV() throws {
        let texto = ExportacionBenchmark.csv(try ejecuciones(["b16-p4b-a", "b16-p4b-b"]))
        let lineas = texto.split(separator: "\n").map(String.init)
        #expect(lineas.first == ExportacionBenchmark.cabeceraCSV.joined(separator: ","))
        #expect(lineas.count == 5) // cabecera + dos medidas + dos longitudes
        #expect(lineas[1].hasSuffix(",tok/s"))
        #expect(lineas[1].contains("prefill_tok_s"))
        #expect(lineas[2].contains("prefill_tok_s@8192"))
        #expect(lineas[4].contains("prefill_tok_s@8192"))
        #expect(!texto.contains("/Volumes/"))
    }

    @Test("La exportación de una selección vacía no fabrica filas")
    func seleccionVacia() throws {
        #expect(ExportacionBenchmark.csv([]) == ExportacionBenchmark.cabeceraCSV.joined(separator: ",") + "\n")
        let texto = try ExportacionBenchmark.json([], fecha: "2026-11-25T09:00:00Z")
        let objeto = try #require(try JSONSerialization.jsonObject(with: Data(texto.utf8)) as? [String: Any])
        let muestras = try #require(objeto["muestras"] as? [[String: Any]])
        #expect(muestras.isEmpty)
        #expect(objeto["procedencia"] as? String == "Brida · historial local")
    }
}
