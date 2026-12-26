//
//  CicloBenchmarkTests.swift — ciclo preparar, confirmar, consultar y fallo
//
//  Dobles deterministas: ningún benchmark real, ninguna red y ningún llavero.
//  La firma usa el firmador falso de la suite y se comprueba que la acción es
//  `benchmark.ejecutar`, la misma que publica `firma estado`.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

nonisolated private func datosCiclo(_ json: String) -> Data { Data(json.utf8) }

nonisolated private struct EjecutorCiclo: EjecutorBackend, Sendable {
    let responder: @Sendable (OrdenBackend, Data?) throws -> Data

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        RespuestaRunner(orden: orden, codigoSalida: 0, datos: try responder(orden, jsonStdin))
    }
}

nonisolated private final class FirmadorRegistro: FirmadorConfirmacionesBrida, @unchecked Sendable {
    private let base = FirmadorFalsoBrida()
    private let candado = NSLock()
    private var registradas: [(String, String)] = []

    var firmas: [(String, String)] { candado.withLock { registradas } }

    func claveLocal() async throws -> ClavePublicaFirmaBrida? { try await base.claveLocal() }
    func asegurarClave() async throws -> ClavePublicaFirmaBrida { try await base.asegurarClave() }
    func crearClavePendiente() async throws -> ClavePublicaFirmaBrida { try await base.crearClavePendiente() }
    func activarClavePendiente() async throws { try await base.activarClavePendiente() }
    func activarClavePendiente(si huella: String) async throws -> Bool {
        try await base.activarClavePendiente(si: huella)
    }
    func actualizarAccionesPermitidas(_ acciones: Set<String>) async {
        await base.actualizarAccionesPermitidas(acciones)
    }

    func firmar(accion: String, huella: String, confirmacion: ConfirmacionHumana?) async throws -> DatosFirmaBrida {
        candado.withLock { registradas.append((accion, huella)) }
        return try await base.firmar(accion: accion, huella: huella, confirmacion: confirmacion)
    }

    func firmarRotacion(clavePublicaNueva: String, huellaClaveActual: String,
                        confirmacion: ConfirmacionHumana?) async throws -> DatosFirmaBrida {
        try await base.firmarRotacion(clavePublicaNueva: clavePublicaNueva,
                                      huellaClaveActual: huellaClaveActual,
                                      confirmacion: confirmacion)
    }
}

nonisolated private enum RespuestasCiclo {
    static let preparada = """
    {"version_contrato":1,"job_id":null,"tipo":"benchmark","estado":"preparado",
     "progreso":{"hechos":0,"total":1,"unidad":"medidas"},
     "red":{"usa":false,"proveedores":[],"peticiones_estimadas":0,"coste_conocido":"local"},
     "lee_llavero":false,
     "propagacion":{"automatizacion":null,"estado":"no_aplica","destinos":[],"iniciada_por_app":false},
     "cancelable":false,"efectos":["carga temporal del modelo"],
     "confirmacion":{"requerida":true,"huella":"sha256:huella","confirmado":false},
     "benchmark":{"modelo":"qwen-05b","motor":"mlx-serve","medidas":["ttft"]},
     "error":{"codigo":"confirmacion","mensaje":"confirme la carga temporal del modelo y la medida antes de empezar"},
     "prevision":null}
    """

    static let aceptada = """
    {"version_contrato":1,"job_id":"b-new","tipo":"benchmark","estado":"aceptado",
     "progreso":{"hechos":0,"total":1,"unidad":"medidas"},
     "red":{"usa":false,"proveedores":[],"peticiones_estimadas":0,"coste_conocido":"local"},
     "lee_llavero":false,
     "propagacion":{"automatizacion":null,"estado":"no_aplica","destinos":[],"iniciada_por_app":false},
     "cancelable":true,"efectos":["carga temporal del modelo"],
     "confirmacion":{"requerida":true,"huella":"sha256:huella","confirmado":true},
     "benchmark":{"modelo":"qwen-05b","motor":"mlx-serve","medidas":["ttft"]},
     "error":null,"prevision":null}
    """

    static let completada = """
    {"version_contrato":1,"job_id":"b-new","tipo":"benchmark","estado":"completado",
     "progreso":{"hechos":1,"total":1,"unidad":"medidas"},
     "red":{"usa":false,"proveedores":[],"peticiones_estimadas":0,"coste_conocido":"local"},
     "lee_llavero":false,
     "propagacion":{"automatizacion":null,"estado":"no_aplica","destinos":[],"iniciada_por_app":false},
     "cancelable":false,"aplazado":null,"error":null}
    """

    static let historial = """
    {"version_contrato":1,"total":2,"total_trabajos":1,"nota_cache":null,"error":null,
     "ejecuciones":[
      {"job_id":"b-old","fecha":"2026-11-24 22:00:00","estado":"completado","modelo":"qwen-05b",
       "motor":"mlx-serve","version":"v0.46.0","revision":"a","cuantizacion":"4bit","contexto":32768,
       "perfil":"completo","longitudes_prompt":[1024],"profundidades_generacion":[8192],
       "chip":"Apple M4 Max","ram_gib":128.0,"macos":"15.6","concurrente":false,"cache":"fria",
       "duracion_s":1.0,"medidas_pedidas":["ttft"],"medidas_registradas":["benchmark"],
       "resultado":{"ttft_s":0.9,"prefill_tok_s":null,"prefill_por_longitud":{},"decode_tok_s":null,
                    "memoria_gib":null,"carga_s":null},"aplazado":null,"error":null},
      {"job_id":"b-new","fecha":"2026-11-30 12:00:00","estado":"completado","modelo":"qwen-05b",
       "motor":"mlx-serve","version":"v0.46.0","revision":"a","cuantizacion":"4bit","contexto":32768,
       "perfil":"completo","longitudes_prompt":[1024],"profundidades_generacion":[8192],
       "chip":"Apple M4 Max","ram_gib":128.0,"macos":"15.6","concurrente":true,"cache":"fria",
       "duracion_s":0.5,"medidas_pedidas":["ttft"],"medidas_registradas":["benchmark"],
       "resultado":{"ttft_s":0.4,"prefill_tok_s":null,"prefill_por_longitud":{},"decode_tok_s":null,
                    "memoria_gib":null,"carga_s":null},"aplazado":null,"error":null}],
     "trabajos":[
      {"job_id":"b-new","tipo":"benchmark","estado":"completado","modalidad":"texto",
       "modelo":"qwen-05b","motor":"mlx-serve","fecha":"2026-11-30 12:00:00","paso":"completado",
       "aplazado":null,"error":null}]}
    """
}

nonisolated private final class RegistroCuerpos: @unchecked Sendable {
    private let candado = NSLock()
    private var anotados: [String] = []
    func anotar(_ cuerpo: String) { candado.withLock { anotados.append(cuerpo) } }
    var todos: [String] { candado.withLock { anotados } }
}

@Suite("Ciclo del benchmark", .serialized, .estadoDePruebaPropio)
@MainActor
struct CicloBenchmarkTests {
    @Test("Preparar, confirmar con firma y consultar selecciona la ejecución nueva")
    func cicloCompleto() async throws {
        let registro = FirmadorRegistro()
        let cuerpos = RegistroCuerpos()
        let ejecutor = EjecutorCiclo { orden, stdin in
            if let stdin { cuerpos.anotar(String(decoding: stdin, as: UTF8.self)) }
            switch orden {
            case .benchmarkEjecutar:
                let objeto = (try? JSONSerialization.jsonObject(with: stdin ?? Data())) as? [String: Any]
                let confirmando = objeto?["confirmacion"] != nil
                return datosCiclo(confirmando ? RespuestasCiclo.aceptada : RespuestasCiclo.preparada)
            case .trabajoEstado:
                return datosCiclo(RespuestasCiclo.completada)
            case .benchmarkHistorial:
                return datosCiclo(RespuestasCiclo.historial)
            default:
                throw DobleAlmacenError.sinRespuesta(orden)
            }
        }
        let almacen = AlmacenBenchmarks(ejecutor: ejecutor, firmador: registro,
                                        avisar: { _, _ in })
        almacen.modelo = "qwen-05b"
        almacen.motor = "mlx-serve"
        almacen.medidas = ["ttft"]
        almacen.longitudesPrompt = [1024]
        almacen.contexto = 32768
        almacen.concurrente = true
        // Un resultado anterior no debe sobrevivir a la medición nueva.
        almacen.resultado = try JSONDecoder().decode(
            EjecucionBenchmark.self,
            from: datosCiclo(#"{"job_id":"b-old","estado":"completado","modelo":"qwen-05b","motor":"mlx-serve","medidas_pedidas":["ttft"],"medidas_registradas":["benchmark"],"resultado":{"ttft_s":0.9},"error":null}"#)
        )

        await almacen.preparar()
        #expect(almacen.fase == .esperandoConfirmacion)
        #expect(almacen.resultado == nil)
        let huella = try #require(almacen.preparacion?.confirmacion?.huella)
        await almacen.confirmar(confirmacion: .trasClicExplicito(
            accion: AccionFirmableBrida.benchmarkEjecutar.rawValue, huella: huella
        ))
        #expect(almacen.fase == .ejecutando)
        #expect(almacen.trabajo?.jobId == "b-new")
        #expect(registro.firmas.count == 1)
        #expect(registro.firmas.first?.0 == "benchmark.ejecutar")
        #expect(registro.firmas.first?.1 == huella)

        await almacen.consultar()
        #expect(almacen.fase == .listo)
        #expect(almacen.resultado?.jobId == "b-new")
        #expect(almacen.resultado?.chip == "Apple M4 Max")
        #expect(almacen.resultado?.ramGib == 128.0)
        #expect(almacen.resultado?.macos == "15.6")
        #expect(almacen.resultado?.concurrente == true)
        #expect(almacen.trabajosFiltrados.map(\.jobId) == ["b-new"])

        let preparacion = try #require(cuerpos.todos.first)
        #expect(preparacion.contains("\"contexto\":32768"))
        #expect(preparacion.contains("\"concurrente\":true"))
        #expect(preparacion.contains("\"longitudes_prompt\":[1024]"))
        #expect(cuerpos.todos.count >= 2)
    }

    @Test("Un trabajo fallido cierra la fase en error y no deja el resultado viejo")
    func falloTerminaEnError() async throws {
        let fallida = """
        {"version_contrato":1,"job_id":"b-fail","tipo":"benchmark","estado":"fallido",
         "progreso":{"hechos":0,"total":1,"unidad":"medidas"},
         "red":{"usa":false,"proveedores":[],"peticiones_estimadas":0,"coste_conocido":"local"},
         "lee_llavero":false,
         "propagacion":{"automatizacion":null,"estado":"no_aplica","destinos":[],"iniciada_por_app":false},
         "cancelable":false,"aplazado":null,
         "error":{"codigo":"ejecucion","mensaje":"memoria insuficiente para cargar el modelo"}}
        """
        let ejecutor = EjecutorCiclo { orden, _ in
            guard case .trabajoEstado = orden else { throw DobleAlmacenError.sinRespuesta(orden) }
            return datosCiclo(fallida)
        }
        let almacen = AlmacenBenchmarks(ejecutor: ejecutor, firmador: FirmadorFalsoBrida())
        almacen.trabajo = JobBenchmark(jobId: "b-fail", estado: .ejecutando,
                                       progreso: nil, cancelable: true)
        almacen.resultado = try JSONDecoder().decode(
            EjecucionBenchmark.self,
            from: datosCiclo(#"{"job_id":"b-old","estado":"completado","modelo":"qwen-05b","motor":"mlx-serve","medidas_pedidas":["ttft"],"medidas_registradas":["benchmark"],"resultado":{"ttft_s":0.9},"error":null}"#)
        )

        await almacen.consultar()
        #expect(almacen.fase == .error)
        #expect(almacen.fase != FaseBenchmark.ejecutando)
        #expect(almacen.resultado == nil)
        #expect(almacen.errorTexto?.contains("memoria insuficiente") == true)
        #expect(almacen.trabajo?.estado == EstadoTrabajo.fallido)
    }

    @Test("Un estado ilegible también cierra en error en vez de quedarse ejecutando")
    func estadoIlegibleTerminaEnError() async {
        let ejecutor = EjecutorCiclo { _, _ in datosCiclo("no es json") }
        let almacen = AlmacenBenchmarks(ejecutor: ejecutor, firmador: FirmadorFalsoBrida())
        almacen.trabajo = JobBenchmark(jobId: "b-roto", estado: .ejecutando,
                                       progreso: nil, cancelable: true)
        await almacen.consultar()
        #expect(almacen.fase == .error)
        #expect(almacen.errorTexto != nil)
    }
}
