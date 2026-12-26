//
//  PruebasPesadasMotoresTests.swift — estado de pruebas pesadas en Motores
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Pruebas pesadas en Motores", .estadoDePruebaPropio)
struct PruebasPesadasMotoresTests {
    private func crearDirectorioTemporal() throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-pruebas-pesadas-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    @Test("ModoVistaMotores expone la pestaña Pruebas pesadas y su ruta de control UI")
    func pestanaEnMotores() {
        #expect(ModoVistaMotores.allCases.contains(.pruebasPesadas))
        #expect(ModoVistaMotores.pruebasPesadas.titulo == "Pruebas pesadas")
        #expect(SeleccionPestanaMotores(rawValue: "pruebasPesadas") == .vista(.pruebasPesadas))
    }

    @Test("Carga caso, estado, hora y resultado desde pruebas-pesadas.json y .jsonl")
    func cargaCompletaDesdeEstadoLocal() throws {
        let dir = try crearDirectorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }

        let estadoJSON = """
        {
          "hechos": {
            "idol3d": {
              "intentos": 2,
              "ultimo": 1795759798.5,
              "estado": "completado",
              "job_id": "b4e92bf5",
              "duracion_s": 92.8,
              "wired_pico_gib": 47.6,
              "motivo": ""
            },
            "magnitude": {
              "intentos": 0,
              "ultimo": 0,
              "estado": "pendiente",
              "job_id": "d30b23cc",
              "duracion_s": 21.3,
              "wired_pico_gib": 73.8,
              "motivo": "guardia reforzada: memoria libre 4,4 GB"
            },
            "comparativa:qwen3.8-flash-next": {
              "intentos": 1,
              "ultimo": 1795984835.9,
              "estado": "medido",
              "job_id": null,
              "duracion_s": 3090.5,
              "wired_pico_gib": null,
              "motivo": ""
            }
          }
        }
        """
        let jsonl = """
        {"fecha": "2026-11-27 11:44:47", "caso": "magnitude", "nombre": "Qwen3.8 Flash Next Q2_0 con Magnitude (benchmark corto)", "clase": "benchmark", "resultado": "cancelado", "duracion_s": 21.3, "wired_pico_gib": 73.8, "motivo": "guardia reforzada"}
        {"fecha": "2026-11-30 16:40:35", "caso": "comparativa:qwen3.8-flash-next", "nombre": "Comparativa de motores de qwen3.8-flash-next", "clase": "comparativa", "resultado": "medido", "duracion_s": 3090.5, "resumen": "sin cambio: el motor actual (strata) sigue siendo el mejor"}
        """
        try Data(estadoJSON.utf8).write(to: dir.appendingPathComponent("pruebas-pesadas.json"))
        try Data(jsonl.utf8).write(to: dir.appendingPathComponent("pruebas-pesadas.jsonl"))

        let lectura = try LectorPruebasPesadas.cargar(desde: dir)
        #expect(lectura.casos.count == 3)

        let idol = try #require(lectura.casos.first { $0.id == "idol3d" })
        #expect(idol.origen == .planFijo)
        #expect(idol.estado == .completado)
        #expect(idol.hora != nil)
        #expect(idol.horaTexto != "Sin ejecutar")
        #expect(idol.resultadoTexto.contains("47,6 GB"))

        let magnitude = try #require(lectura.casos.first { $0.id == "magnitude" })
        #expect(magnitude.origen == .planFijo)
        #expect(magnitude.estado == .pendiente)
        // ultimo == 0 recurre a la última fecha del historial jsonl
        #expect(magnitude.hora != nil)
        #expect(magnitude.horaTexto == "27/11/26 11:44")
        #expect(magnitude.resultadoTexto.contains("guardia reforzada"))

        let comparativa = try #require(lectura.casos.first { $0.id == "comparativa:qwen3.8-flash-next" })
        #expect(comparativa.origen == .comparativa)
        #expect(comparativa.estado == .medido)
        #expect(comparativa.hora != nil)
        #expect(comparativa.resultadoTexto.contains("strata"))
    }

    @Test("Carpeta sin archivo devuelve lista vacía sin error; JSON corrupto devuelve error")
    func estadosVacioYError() throws {
        let dir = try crearDirectorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }

        let vacio = try LectorPruebasPesadas.cargar(desde: dir)
        #expect(vacio.casos.isEmpty)
        #expect(vacio.enCurso == nil)

        try Data("{invalido".utf8).write(to: dir.appendingPathComponent("pruebas-pesadas.json"))
        #expect(throws: Error.self) {
            _ = try LectorPruebasPesadas.cargar(desde: dir)
        }
    }

    @Test("Rechaza enlaces simbólicos que escapen del directorio de estado")
    func rechazaSymlinkFueraDeEstado() throws {
        let dir = try crearDirectorioTemporal()
        let fuera = try crearDirectorioTemporal()
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: fuera)
        }
        let objetivo = fuera.appendingPathComponent("otro.json")
        try Data("{\"hechos\":{}}".utf8).write(to: objetivo)
        try FileManager.default.createSymbolicLink(
            at: dir.appendingPathComponent("pruebas-pesadas.json"),
            withDestinationURL: objetivo
        )
        #expect(throws: Error.self) {
            _ = try LectorPruebasPesadas.cargar(desde: dir)
        }
    }

    @Test("Detecta ventana en curso y aplica filtros por origen y estado")
    func enCursoYFiltros() throws {
        let dir = try crearDirectorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }

        let estadoJSON = """
        {
          "en_curso": { "pid": 4242, "inicio": 1795984835.0, "casos": ["wan14b", "h3video"] },
          "hechos": {
            "wan14b": { "intentos": 0, "ultimo": 0, "estado": "pendiente", "motivo": "" },
            "comparativa:hy4-flash": { "intentos": 1, "ultimo": 1795979828.0, "estado": "medido", "duracion_s": 547.3, "motivo": "" }
          }
        }
        """
        try Data(estadoJSON.utf8).write(to: dir.appendingPathComponent("pruebas-pesadas.json"))

        let lectura = try LectorPruebasPesadas.cargar(desde: dir)
        let enCurso = try #require(lectura.enCurso)
        #expect(enCurso.casos == ["wan14b", "h3video"])
        #expect(enCurso.inicio != nil)

        let soloPlan = lectura.casos.filter { $0.coincide(origen: .planFijo, estado: nil, consulta: "") }
        #expect(soloPlan.map(\.id) == ["wan14b", "h3video"])
        #expect(soloPlan.allSatisfy { $0.estado == .enCurso })
        let soloComp = lectura.casos.filter { $0.coincide(origen: .comparativa, estado: .medido, consulta: "hy4") }
        #expect(soloComp.map(\.id) == ["comparativa:hy4-flash"])
    }

    @MainActor
    @Test("Resume el envoltorio repetitivo del motivo y humaniza los nombres de comparativa")
    func resumeMotivoYHumanizaComparativa() {
        let bruto = "«Qwen3.8 Flash Next Q2_0 con Magnitude (benchmark corto)» no se completó tras 2 intentos (guardia reforzada: memoria libre 4.4 GB < 22.0 GB (suelo 16.0)); no se reintenta solo. Revisar a mano."
        let breve = CasoPruebaPesada.resumirNota(bruto)
        #expect(breve == "guardia reforzada: memoria libre 4.4 GB < 22.0 GB (suelo 16.0)")

        let caso = CasoPruebaPesada(
            id: "comparativa:qwen3.8-flash-next",
            nombre: "Comparativa de motores de qwen3.8-flash-next",
            origen: .comparativa,
            clase: "comparativa",
            estado: .medido,
            estadoBruto: "medido",
            hora: nil,
            horaDesdeHistorial: false,
            intentos: 1,
            duracionS: 3090.5,
            picoWiredGiB: nil,
            jobId: nil,
            resumen: nil,
            motivo: nil
        )
        #expect(caso.tituloPresentado(nombres: ["qwen3.8-flash-next": "Qwen3.8 Flash Next"]) == "Comparativa · Qwen3.8 Flash Next")
    }
}
