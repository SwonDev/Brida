//
//  PerfilesRendimientoTests — contrato de `perfil-rendimiento` y su orden
//
//  Se fija la forma del informe que devuelve el backend, el sobre de error, el cuerpo que
//  viaja por stdin y el mapeo de argv a orden. No arranca ningún modelo ni toca el estado real.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Perfiles de rendimiento", .estadoDePruebaPropio)
struct PerfilesRendimientoTests {
    private static let informeJSON = """
    {
      "estado": "ok", "error": null, "ram_gib": 128.0, "activo": "equilibrado", "previo_disponible": true,
      "perfiles": [
        {"id": "economico", "nombre": "Económico", "reserva_extra_gib": 4.0, "presupuesto_gib": 116.0,
         "modelos": [{"id": "alfa", "nombre": "Alfa", "fijado": ["contexto"], "sin_dato": false,
                      "contexto": 8192, "contexto_actual": 32768, "slots": 1, "slots_actual": 2,
                      "motor": "mlx", "motor_actual": "llamacpp", "motor_fuente": "medido",
                      "memoria_gib": 21.5, "memoria_actual_gib": 27.0, "cabe": true,
                      "tok_s_actual": 40.0, "tok_s_plan": 95.0, "delta_bench_pct": 137.5,
                      "mejora_bench": true}]},
        {"id": "equilibrado", "nombre": "Equilibrado", "reserva_extra_gib": 0.0, "presupuesto_gib": 120.0,
         "modelos": [{"id": "beta", "nombre": "Beta", "fijado": [], "sin_dato": true,
                      "contexto": 8192, "contexto_actual": 8192, "slots": 1, "slots_actual": 1,
                      "motor": null, "motor_actual": null, "motor_fuente": "actual",
                      "memoria_gib": null, "memoria_actual_gib": null, "cabe": null}]},
        {"id": "maximo", "nombre": "Máximo", "reserva_extra_gib": 0.0, "presupuesto_gib": 120.0, "modelos": []}
      ]
    }
    """

    @Test func decodificaElInformeConLosNombresDelBackend() throws {
        let informe = try JSONDecoder().decode(InformePerfilesRendimiento.self, from: Data(Self.informeJSON.utf8))
        #expect(informe.activo == "equilibrado")
        #expect(informe.previoDisponible)
        #expect(informe.ramGib == 128.0)
        #expect(informe.perfiles.map { $0.id } == ["economico", "equilibrado", "maximo"])

        let alfa = try #require(informe.perfiles.first?.modelos.first)
        #expect(alfa.fijado == ["contexto"])
        #expect(alfa.contexto == 8192)
        #expect(alfa.contextoActual == 32768)
        #expect(alfa.motor == "mlx")
        #expect(alfa.motorFuente == "medido")
        #expect(alfa.memoriaGib == 21.5)
        #expect(alfa.cabe == true)
        #expect(alfa.tokSActual == 40.0)
        #expect(alfa.tokSPlan == 95.0)
        #expect(alfa.deltaBenchPct == 137.5)
        #expect(alfa.mejoraBench == true)
    }

    /// Lo fijado solo se le atribuye a la persona si consta que lo puso ella.
    @Test func diceQuienFijoCadaAjuste() throws {
        func lineas(_ origen: String) throws -> [String] {
            RendimientoAjustesVista.fijados(try JSONDecoder().decode(PlanModeloRendimiento.self, from: Data("""
            {"id": "a", "nombre": "A", "fijado": ["contexto", "motor_elegido", "parallel_slots"], \(origen) "sin_dato": false,
             "contexto": 8192, "contexto_actual": 8192, "slots": 4, "slots_actual": 4, "motor": "llamacpp",
             "motor_actual": "llamacpp", "motor_fuente": "actual", "memoria_gib": 9.0, "memoria_actual_gib": 9.0, "cabe": true}
            """.utf8)))
        }
        #expect(try lineas("") == ["Fijado en los ajustes del modelo: contexto, motor, peticiones"])
        #expect(try lineas(#""origen_fijado": {"contexto": "persona", "motor_elegido": "brida", "parallel_slots": "sin_saber"},"#) == [
            "Fijado por ti: contexto", "Ajustado por Brida al añadirlo o al probarlo: motor", "Fijado en los ajustes del modelo: peticiones",
        ])
    }

    /// El delta frente a las medidas de referencia llega a la pantalla con sus cifras; sin medida no hay nada que comparar y no se dice nada.
    @Test func laVelocidadDelPlanSeCuentaConLaMedidaYSinElla() throws {
        let informe = try JSONDecoder().decode(InformePerfilesRendimiento.self, from: Data(Self.informeJSON.utf8))
        let alfa = try #require(informe.perfiles.first?.modelos.first)
        let medido = try #require(RendimientoAjustesVista.textoVelocidad(alfa))
        #expect(medido.contains("40"))
        #expect(medido.contains("95"))
        #expect(medido.contains("+137,5") || medido.contains("+137.5"))

        let sinMedida = try JSONDecoder().decode(PlanModeloRendimiento.self, from: Data("""
        {"id": "beta", "nombre": "Beta", "fijado": [], "sin_dato": false, "contexto": 8192,
         "contexto_actual": 8192, "slots": 4, "slots_actual": 1, "motor": "llamacpp",
         "motor_actual": "llamacpp", "motor_fuente": "sin medida", "memoria_gib": 9.0,
         "memoria_actual_gib": 9.0, "cabe": true, "tok_s_actual": null, "tok_s_plan": null,
         "delta_bench_pct": 0.0, "mejora_bench": false}
        """.utf8))
        #expect(RendimientoAjustesVista.textoVelocidad(sinMedida) == nil)

        let sinCambioDeMotor = try JSONDecoder().decode(PlanModeloRendimiento.self, from: Data("""
        {"id": "gama", "nombre": "Gama", "fijado": [], "sin_dato": false, "contexto": 16384,
         "contexto_actual": 32768, "slots": 1, "slots_actual": 2, "motor": "mlx", "motor_actual": "mlx",
         "motor_fuente": "actual", "memoria_gib": 12.0, "memoria_actual_gib": 20.0, "cabe": true,
         "tok_s_actual": null, "tok_s_plan": null, "delta_bench_pct": 0.0, "mejora_bench": false}
        """.utf8))
        #expect(RendimientoAjustesVista.textoVelocidad(sinCambioDeMotor) == nil)

        let mismaMedida = try JSONDecoder().decode(PlanModeloRendimiento.self, from: Data("""
        {"id": "delta-cero", "nombre": "Delta cero", "fijado": [], "sin_dato": false, "contexto": 8192,
         "contexto_actual": 8192, "slots": 2, "slots_actual": 2, "motor": "mlx", "motor_actual": "mlx",
         "motor_fuente": "medido", "memoria_gib": 8.0, "memoria_actual_gib": 8.0, "cabe": true,
         "tok_s_actual": 42.0, "tok_s_plan": 42.0, "delta_bench_pct": 0.0, "mejora_bench": false}
        """.utf8))
        #expect(RendimientoAjustesVista.textoVelocidad(mismaMedida)?.contains("+0 %") == true)
    }

    /// Un rechazo del backend se lee en el panel y no borra el plan que ya estaba a la vista.
    @Test @MainActor func unRechazoSeLeeEnElPanelSinPerderElPlan() async throws {
        let almacen = await AlmacenPerfilesRendimiento(cliente: BackendCliente(ejecutor: EjecutorPerfilesFijo()))
        await almacen.cargar()
        #expect(almacen.fase == .listo)
        #expect(almacen.informe != nil)
        let exito = await almacen.revertir()
        #expect(!exito)
        #expect(almacen.fase == .listo)
        #expect(almacen.informe != nil)
        #expect(almacen.aviso?.contains("deshacer") == true)
    }

    @Test @MainActor func cancelarCambioAlSalirDeAjustesNoDejaAvisoTardio() async throws {
        let almacen = AlmacenPerfilesRendimiento(cliente: BackendCliente(ejecutor: EjecutorPerfilesCancelable()))
        await almacen.cargar()
        let tarea = Task { await almacen.aplicar(.economico) }
        #expect(await esperarConPlazo(cada: .milliseconds(1)) { almacen.ocupado })
        tarea.cancel() // Simula el onDisappear de RendimientoAjustesVista.
        #expect(await tarea.value == false)
        #expect(!almacen.ocupado)
        #expect(almacen.aviso == nil)
        #expect(almacen.informe?.activo == "equilibrado")
    }

    @Test func un_modelo_sin_dato_no_inventa_memoria() throws {
        let informe = try JSONDecoder().decode(InformePerfilesRendimiento.self, from: Data(Self.informeJSON.utf8))
        let beta = try #require(informe.perfiles.dropFirst().first?.modelos.first)
        #expect(beta.sinDato)
        #expect(beta.memoriaGib == nil)
        #expect(beta.cabe == nil)
    }

    @Test func el_sobre_de_error_se_descodifica_con_su_codigo() throws {
        let datos = Data(#"{"estado":"error","error":{"codigo":"entrada","mensaje":"perfil desconocido: turbo"}}"#.utf8)
        let sobre = try JSONDecoder().decode(SobreErrorPerfilesRendimiento.self, from: datos)
        #expect(sobre.estado == "error")
        #expect(sobre.error?.codigo == "entrada")
        #expect(sobre.error?.mensaje == "perfil desconocido: turbo")
    }

    @Test func aplicar_envia_version_contrato_accion_y_perfil() throws {
        let aplicar = try JSONEncoder().encode(AccionPerfilRendimiento.aplicar(.maximo).cuerpo)
        let objeto = try #require(JSONSerialization.jsonObject(with: aplicar) as? [String: Any])
        #expect(objeto["version_contrato"] as? Int == 1)
        #expect(objeto["accion"] as? String == "aplicar")
        #expect(objeto["perfil"] as? String == "maximo")
        #expect(Set(objeto.keys) == ["version_contrato", "accion", "perfil"])
    }

    /// El motor con su porqué, la memoria conjunta y lo aprendido llegan enteros desde el backend.
    @Test func decodificaMotorConvivenciaYLoAprendido() throws {
        let informe = try InformeRendimientoDePrueba.completo()
        let motor = try #require(informe.motores?["alfa"])
        #expect(motor.nombre == "MLX")
        #expect(motor.porQue == "En este Mac fue más rápido que llama.cpp.")
        #expect(motor.capacidades.map(\.estado) == ["probada", "caducada"])

        let convivencia = try #require(informe.convivencia)
        #expect(convivencia.presupuestoGib == 84.8)
        #expect(convivencia.modelos.first?.motivo?.contains("Gama") == true)
        #expect(convivencia.esperas.map(\.id) == ["beta"])

        let autoajuste = try #require(informe.autoajuste)
        #expect(autoajuste.ajustados == ["alfa"], "un modelo con dos ajustes sale una sola vez")
        #expect(autoajuste.ajustes(de: "alfa").map(\.campo) == ["max_memoria", "parallel_slots"])
        #expect(autoajuste.excluidos == ["beta"])
        #expect(informe.nombre(de: "alfa") == "Alfa")
    }

    @Test func unBackendAnteriorSinEsosBloquesSeSigueLeyendo() throws {
        let informe = try JSONDecoder().decode(InformePerfilesRendimiento.self, from: Data(Self.informeJSON.utf8))
        #expect(informe.convivencia == nil)
        #expect(informe.autoajuste == nil)
        #expect(informe.motores == nil)
    }

    @Test(arguments: [(AccionPerfilRendimiento.deshacer(modelo: "alfa"), "deshacer"),
                      (.permitirAjustes(modelo: "alfa", true), "incluir"),
                      (.permitirAjustes(modelo: "alfa", false), "excluir")])
    func lasAccionesSobreUnModeloEnvianSuIdYNoUnPerfil(_ accion: AccionPerfilRendimiento, _ nombre: String) throws {
        let datos = try JSONEncoder().encode(accion.cuerpo)
        let objeto = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
        #expect(objeto["accion"] as? String == nombre)
        #expect(objeto["modelo"] as? String == "alfa")
        #expect(Set(objeto.keys) == ["version_contrato", "accion", "modelo"])
    }

    @Test func ningunCampoFijadoSaleConSuClaveInterna() {
        for clave in ["parallel_slots", "motor_elegido", "max_memoria", "guardia_gb", "cache_type_k"] {
            #expect(RendimientoAjustesVista.nombreCampo(clave) != clave)
        }
    }

    @Test func revertir_envia_version_contrato_y_no_envia_perfil() throws {
        let revertir = try JSONEncoder().encode(AccionPerfilRendimiento.revertir.cuerpo)
        let objeto = try #require(JSONSerialization.jsonObject(with: revertir) as? [String: Any])
        #expect(objeto["version_contrato"] as? Int == 1)
        #expect(objeto["accion"] as? String == "revertir")
        #expect(objeto["perfil"] == nil)
    }

    /// Ningún archivo de la unidad puede terminar la app (ni cerrarBrida, ni NSApp.terminate, ni exit).
    @Test func ninguna_hoja_de_la_unidad_termina_la_app() throws {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let archivos = [
            "Sources/GestorModelos/VistaAjustes+Rendimiento.swift",
            "Sources/GestorModelos/AlmacenPerfilesRendimiento.swift",
            "Sources/GestorModelos/MotorYAjustesFicha.swift",
            "Sources/GestorModelosCore/Contratos/PerfilesRendimiento.swift",
            "Sources/GestorModelosCore/Runner/BackendCliente+PerfilesRendimiento.swift",
        ]
        let prohibidos = ["cerrarBrida", "NSApp.terminate", "exit(", "Darwin.exit"]
        for relativo in archivos {
            let texto = try String(contentsOf: raiz.appendingPathComponent(relativo), encoding: .utf8)
            for token in prohibidos {
                #expect(!texto.contains(token), "\(relativo) contiene \(token)")
            }
        }
    }

    @Test func argv_mapea_a_las_dos_ordenes_del_backend() {
        #expect(OrdenBackend(argv: ["perfil-rendimiento", "--json"]) == .perfilesRendimiento)
        #expect(OrdenBackend(argv: ["perfil-rendimiento", "--json-stdin"]) == .perfilesRendimientoCambio)
        #expect(OrdenBackend.perfilesRendimiento.argumentos == ["perfil-rendimiento", "--json"])
        #expect(OrdenBackend.perfilesRendimientoCambio.argumentos == ["perfil-rendimiento", "--json-stdin"])
        #expect(OrdenBackend.perfilesRendimientoCambio.usaStdinJSON)
        #expect(!OrdenBackend.perfilesRendimiento.usaStdinJSON)
    }
}

/// Ejecutor fijo para el panel: el informe se lee y el cambio se rechaza, como el backend cuando ya no
/// queda ningún paso que deshacer.
private struct EjecutorPerfilesFijo: EjecutorBackend {
    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        if orden == .perfilesRendimiento {
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(Self.informe.utf8))
        }
        let error = #"{"version_contrato":1,"estado":"error","error":{"codigo":"entrada","mensaje":"no hay un cambio de perfil que deshacer"}}"#
        return RespuestaRunner(orden: orden, codigoSalida: 1, datos: Data(error.utf8))
    }

    private static let informe = """
    {"estado": "ok", "error": null, "ram_gib": 128.0, "activo": "equilibrado", "previo_disponible": false,
     "perfiles": [{"id": "equilibrado", "nombre": "Equilibrado", "reserva_extra_gib": 0.0,
                   "presupuesto_gib": 120.0, "modelos": []}]}
    """
}

/// Mantiene una mutación pendiente hasta que el almacén recibe cancelación.
private struct EjecutorPerfilesCancelable: EjecutorBackend {
    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        if orden == .perfilesRendimiento {
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(Self.informe.utf8))
        }
        try await Task.sleep(for: .seconds(30))
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(Self.informe.utf8))
    }

    private static let informe = #"{"estado":"ok","error":null,"ram_gib":128,"activo":"equilibrado","previo_disponible":false,"perfiles":[{"id":"economico","nombre":"Económico","reserva_extra_gib":4,"presupuesto_gib":116,"modelos":[]},{"id":"equilibrado","nombre":"Equilibrado","reserva_extra_gib":0,"presupuesto_gib":120,"modelos":[]},{"id":"maximo","nombre":"Máximo","reserva_extra_gib":0,"presupuesto_gib":120,"modelos":[]}]}"#
}

/// Vía real: `BackendCliente` → `BackendProcessRunner` → `modelos-control` → `app_api`. Requiere
/// `GESTOR_LIB_BORRADOR` (la biblioteca que se prueba) y `BRIDA_TMP` (raíz de temporales de la
/// biblioteca). Sin ellas la prueba queda desactivada y se cuenta como omitida.
@Suite("Perfiles de rendimiento: Runner real contra el CLI del borrador", .estadoDePruebaPropio)
struct PerfilesRendimientoRunnerRealTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["GESTOR_LIB_BORRADOR"] != nil
                       && ProcessInfo.processInfo.environment["BRIDA_TMP"] != nil))
    func runnerRealDecodificaInformeYCambios() async throws {
        let entorno = ProcessInfo.processInfo.environment
        let lib = try #require(entorno["GESTOR_LIB_BORRADOR"])
        let tmp = try #require(entorno["BRIDA_TMP"])
        let draft = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let cli = draft.appendingPathComponent("bin/modelos-control").path
        let aislado = URL(fileURLWithPath: tmp).appendingPathComponent("pruebas-gestor")
            .appendingPathComponent("r6-12-runner-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: aislado, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: aislado) }

        // El runner solo reenvía al hijo su lista blanca: GESTOR_LIB se fija en un envoltorio dentro del aislamiento.
        let envoltorio = aislado.appendingPathComponent("modelos-control")
        let script = "#!/bin/sh\nGESTOR_LIB='\(lib)' exec '\(cli)' \"$@\"\n"
        try script.write(to: envoltorio, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: envoltorio.path)

        let base = ["BRIDA_TMP": tmp, "GESTOR_PRUEBA": aislado.path, "HOME": entorno["HOME"] ?? NSHomeDirectory()]
        let cliente = BackendCliente(ejecutor: BackendProcessRunner(configuracion: .init(
            binario: envoltorio, entornoBase: base, reenviaAislamientoPrueba: true)))

        let informe = try await cliente.perfilesRendimiento()
        #expect(informe.estado == "ok")
        #expect(informe.perfiles.map { $0.id } == ["economico", "equilibrado", "maximo"])

        let aplicado = try await cliente.cambiarPerfilRendimiento(.aplicar(.economico))
        #expect(aplicado.activo == "economico")
        #expect(aplicado.previoDisponible)

        let revertido = try await cliente.cambiarPerfilRendimiento(.revertir)
        #expect(revertido.activo == "equilibrado")
    }
}
