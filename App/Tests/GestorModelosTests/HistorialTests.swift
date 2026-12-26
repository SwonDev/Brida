//
//  HistorialTests.swift — extensiones aditivas de `benchmark-ejecutar`
//
//  Las dos fixtures son lecturas reales del backend: `benchmark-historial
//  --json` y `benchmark-ejecutar --json-stdin` SIN confirmación (no crea
//  trabajo). Nunca se lanza un benchmark en las pruebas.
//

import Foundation
import GestorModelosCore
@testable import GestorModelos
import Testing

@Suite("Historial y previsión aditivas", .estadoDePruebaPropio)
struct HistorialTests {
    @Test("El historial real decodifica ejecuciones, condiciones y prefill por longitud")
    func historialReal() throws {
        let respuesta = try Fixture.decodificar(RespuestaHistorialBenchmark.self, "historial_real")
        #expect(respuesta.versionContrato.valor == 1)
        #expect(respuesta.total == 2)
        #expect(respuesta.error == .ninguno)
        #expect(respuesta.ejecuciones.count == 2)
        #expect(respuesta.trabajos.isEmpty)
        #expect(respuesta.totalTrabajos == 0)
        let primera = try #require(respuesta.ejecuciones.first)
        #expect(primera.jobId == "e1cd9c38")
        #expect(primera.perfil == "completo")
        #expect(primera.contexto == 32768)
        #expect(primera.resultado?.prefillPorLongitud["8192"] == 39371.4)
        #expect(primera.resultado?.memoriaGib == 1.4)
        #expect(primera.aplazado == nil)
        let fallida = try #require(respuesta.ejecuciones.last)
        #expect(fallida.resultado?.ttftS == nil)
        #expect(fallida.resultado?.prefillPorLongitud.isEmpty == true)
    }

    @Test("El historial trae chip, RAM, macOS y los trabajos de todas las modalidades")
    func hardwareYTrabajos() throws {
        let json = """
        {"version_contrato":1,"total":1,"total_trabajos":3,"nota_cache":null,"error":null,
         "ejecuciones":[{"job_id":"b-hard","estado":"completado","modelo":"qwen-05b","motor":"mlx-serve",
          "chip":"Apple M4 Max","ram_gib":128.0,"macos":"15.6","concurrente":true,
          "medidas_pedidas":["ttft"],"medidas_registradas":["benchmark"],
          "resultado":{"ttft_s":0.4},"error":null}],
         "trabajos":[
          {"job_id":"b-hard","tipo":"benchmark","estado":"completado","modalidad":"texto","modelo":"qwen-05b",
           "motor":"mlx-serve","fecha":"2026-11-30 12:00:00","paso":"completado","aplazado":null,"error":null},
          {"job_id":"g-img","tipo":"generar","estado":"fallido","modalidad":"imagen","modelo":"sdxl",
           "motor":"comfyui","fecha":"2026-11-30 11:00:00","paso":"fallido","aplazado":null,
           "error":{"codigo":"ejecucion","mensaje":"sin memoria"}},
          {"job_id":"b-voz","tipo":"benchmark_multimedia","estado":"cancelado","modalidad":"audio_voz",
           "modelo":"kokoro","motor":"mlx-audio","fecha":"2026-11-30 10:00:00","paso":"cancelado",
           "aplazado":null,"hijos":2,"error":null}]}
        """
        let respuesta = try JSONDecoder().decode(RespuestaHistorialBenchmark.self, from: Data(json.utf8))
        let ejecucion = try #require(respuesta.ejecuciones.first)
        #expect(ejecucion.chip == "Apple M4 Max")
        #expect(ejecucion.ramGib == 128.0)
        #expect(ejecucion.macos == "15.6")
        #expect(ejecucion.concurrente == true)
        #expect(VistaBenchmarks.equipoHistorial(ejecucion).contains("128"))
        #expect(respuesta.trabajos.count == 3)
        #expect(respuesta.totalTrabajos == 3)
        #expect(Set(respuesta.trabajos.compactMap { $0.modalidad }) == Set(["texto", "imagen", "audio_voz"]))
        #expect(respuesta.trabajos.contains { $0.estado == "fallido" })
        #expect(respuesta.trabajos.contains { $0.estado == "cancelado" })
        // La medida multimedia publica las generaciones que lanzó; el
        // historial no las lista como trabajos aparte.
        #expect(respuesta.trabajos.first { $0.jobId == "b-voz" }?.hijos == 2)
        #expect(respuesta.trabajos.first { $0.jobId == "g-img" }?.hijos == 0)
    }

    @Test("La preparación real trae huella, efectos, perfil y previsión sin ejecutar nada")
    func preparacionReal() throws {
        let respuesta = try Fixture.decodificar(RespuestaBenchmark.self, "preparacion_real")
        #expect(respuesta.jobId == nil)
        #expect(respuesta.error == .fallo(codigo: "confirmacion", mensaje: "confirme la carga temporal del modelo y la medida antes de empezar"))
        #expect(respuesta.confirmacion?.confirmado == false)
        #expect(respuesta.efectos?.count == 3)
        #expect(respuesta.benchmark?.perfil == "completo")
        let prevision = try #require(respuesta.prevision)
        #expect(prevision.duracionEstimadaS == 8.5)
        #expect(prevision.memoriaEstimadaGib == 1.4)
        #expect(prevision.necesitaCarga == true)
        #expect(prevision.procedencia?.memoria?.contains("2026-12-01") == true)
    }

    @Test("El perfil aditivo solo se envía cuando se pide y no rompe el stdin anterior")
    func perfilAditivo() throws {
        let sinPerfil = EntradaBenchmark(modeloId: "m", motor: "mtplx")
        #expect(String(decoding: try sinPerfil.datosJSON(), as: UTF8.self) ==
                #"{"modelo_id":"m","motor":"mtplx","version_contrato":1}"#)
        let conPerfil = EntradaBenchmark(modeloId: "m", motor: "mtplx", perfil: "rapido")
        #expect(String(decoding: try conPerfil.datosJSON(), as: UTF8.self) ==
                #"{"modelo_id":"m","motor":"mtplx","perfil":"rapido","version_contrato":1}"#)
    }

    @Test("`benchmark-ejecutar` conserva medidas y parámetros elegidos en preparación y confirmación")
    func parametrosAditivos() throws {
        let entrada = EntradaBenchmark(
            modeloId: "m", motor: "mtplx", medidas: ["prefill", "decode"], perfil: "rapido",
            longitudesPrompt: [1024, 8192], profundidadesGeneracion: [8192]
        )
        #expect(String(decoding: try entrada.datosJSON(), as: UTF8.self) ==
                #"{"longitudes_prompt":[1024,8192],"medidas":["prefill","decode"],"modelo_id":"m","motor":"mtplx","perfil":"rapido","profundidades_generacion":[8192],"version_contrato":1}"#)

        let vacia = EntradaBenchmark(modeloId: "m", motor: "mtplx",
                                    longitudesPrompt: [], profundidadesGeneracion: [])
        #expect(String(decoding: try vacia.datosJSON(), as: UTF8.self) ==
                #"{"modelo_id":"m","motor":"mtplx","version_contrato":1}"#)
    }

    @Test("El verbo de historial es de lectura y está en la allowlist")
    func verboHistorial() {
        let orden = OrdenBackend.benchmarkHistorial
        #expect(orden.argumentos == ["benchmark-historial", "--json"])
        #expect(orden.usaStdinJSON == false)
        #expect(OrdenBackend(argv: orden.argumentos) == .benchmarkHistorial)
    }
}
