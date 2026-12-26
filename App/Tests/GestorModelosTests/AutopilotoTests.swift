//
//  AutopilotoTests.swift — regresiones
//
//  Solo lectura de fixtures reales de `autopiloto`; ninguna prueba ejecuta
//  reparar ni autopiloto ejecutar, ni lanza descargas o instalaciones.
//

import Foundation
@testable import GestorModelos
@testable import GestorModelosCore
import Testing

@Suite("Contrato `autopiloto` y allowlist", .estadoDePruebaPropio)
struct AutopilotoContratoTests {
    private static let firma = DatosFirmaBrida(
        fecha: "1970-01-01T00:00:00Z", nonce: "nonce-prueba-0001", valor: "Zg=="
    )

    @Test("Estado, diagnóstico y plan reales se decodican sin inventar datos")
    func dtoReales() throws {
        let estado = try Fixture.decodificar(RespuestaEstadoAutopiloto.self, "estado_real")
        #expect(estado.volumenMontado == true)
        #expect(estado.migracionesPendientes.count == 3)
        #expect(estado.migracionesPendientes.first?.destino.contains("runtimes") == true)

        let diagnostico = try Fixture.decodificar(RespuestaDiagnosticoAutopiloto.self,
                                                   "diagnostico_acestep_real")
        #expect(diagnostico.estado == "bloqueado")
        #expect(diagnostico.causa?.codigo == "sin_origen_verificado")
        #expect(diagnostico.reparable == false)

        let plan = try Fixture.decodificar(PlanAutopiloto.self, "plan_listo_real")
        #expect(plan.estado == "listo")
        #expect(plan.esAplicable)
        #expect(plan.huella?.hasPrefix("sha256:") == true)
        #expect(plan.elementos.count == 2)
        #expect(plan.pasos.map(\.accion) == ["descargar", "comprobar"])
        #expect(plan.bytes?.reserva == 21_476_735_111)
        #expect(plan.reversible)
    }

    @Test("Las entradas son cerradas: sin rutas libres y registros acotados a 200")
    func entradasCerradas() throws {
        let objetivo = ObjetivoAutopiloto(tipo: "modelo", id: "civitai:28907")
        let plan = try JSONSerialization.jsonObject(with: EntradaPlanAutopiloto(objetivo: objetivo).datosJSON())
            as? [String: Any]
        #expect(plan?["version_contrato"] as? Int == 1)
        #expect(plan?["accion"] as? String == "preparar")
        let clavesPlan = try #require(plan).keys
        #expect(Set(clavesPlan) == ["version_contrato", "objetivo", "accion"])

        let operacionId = "0123456789abcdef"
        let diagnostico = try JSONSerialization.jsonObject(
            with: EntradaDiagnosticarAutopiloto(objetivo: objetivo, operacionId: operacionId).datosJSON())
            as? [String: Any]
        #expect(diagnostico?["operacion_id"] as? String == operacionId)
        let planEncadenado = try JSONSerialization.jsonObject(
            with: EntradaPlanAutopiloto(objetivo: objetivo, operacionId: operacionId).datosJSON())
            as? [String: Any]
        #expect(planEncadenado?["operacion_id"] as? String == operacionId)

        let logs = try JSONSerialization.jsonObject(
            with: EntradaLogsAutopiloto(objetivo: objetivo, maxRegistros: 999).datosJSON()) as? [String: Any]
        #expect(logs?["max_registros"] as? Int == 200)

        let ejecutar = try JSONSerialization.jsonObject(
            with: EntradaEjecutarAutopiloto(planId: "p1", huella: "sha256:abc", firma: Self.firma,
                                           operacionId: operacionId).datosJSON()) as? [String: Any]
        let clavesEjecutar = try #require(ejecutar).keys
        #expect(Set(clavesEjecutar) == ["version_contrato", "plan_id", "huella", "confirmacion", "operacion_id"])
        #expect(ejecutar?["operacion_id"] as? String == operacionId)
        #expect((ejecutar?["confirmacion"] as? [String: Any])?["firma"] != nil)
        #expect(!HerramientaAutopiloto.allCases.map(\.rawValue).contains("ejecutar"))
    }

    @Test("Solo los verbos `autopiloto` entran por la allowlist y ejecutar requiere huella")
    func allowlist() {
        #expect(OrdenBackend.autopilotoEstado.argumentos == ["autopiloto", "estado", "--json"])
        #expect(OrdenBackend.autopilotoDiagnosticar.argumentos == ["autopiloto", "diagnosticar", "--json-stdin"])
        #expect(OrdenBackend.autopilotoPlan.argumentos == ["autopiloto", "plan", "--json-stdin"])
        #expect(OrdenBackend.autopilotoEjecutar.familiaTrabajo == "B10")
        #expect(!OrdenBackend.autopilotoEjecutar.stdinSinVersionContrato)
        #expect(OrdenBackend.autopilotoEstado.usaStdinJSON == false)
        #expect(OrdenBackend.autopilotoDiagnosticar.limiteStdin == 16 * 1024)
    }
}

@Suite("Asistente y confirmación", .estadoDePruebaPropio)
struct AsistenteTests {
    @Test("`asistir` acepta modelo local y solicitud tipada de forma aditiva")
    func b3Aditivo() throws {
        let json = """
        {"version_contrato":1,"estado":"ok","tarea":"diagnosticar","resumen":"prueba","evidencias":[],
         "propuesta":{"referencia":null,"ids_archivos":[],"motivo":"m","incertidumbres":[]},
         "requiere_confirmacion":true,"error":null,"modelo_id":"hy4-flash",
         "solicitud_herramienta":{"herramienta":"diagnosticar","argumentos":{"objetivo":{"tipo":"motor","id":"acestep"}}}}
        """
        let respuesta = try JSONDecoder().decode(RespuestaAsistencia.self, from: Data(json.utf8))
        #expect(respuesta.modeloId == "hy4-flash")
        #expect(respuesta.solicitudHerramienta?.herramienta == .diagnosticar)
        #expect(respuesta.solicitudHerramienta?.argumentos.objetivo.id == "acestep")
    }

    @Test("Un objetivo con ruta, shell o puntos no se acepta")
    func objetivosValidos() {
        #expect(AlmacenApp.objetivoValido(ObjetivoAutopiloto(tipo: "modelo", id: "civitai:28907")))
        #expect(AlmacenApp.objetivoValido(ObjetivoAutopiloto(tipo: "motor", id: "acestep")))
        #expect(!AlmacenApp.objetivoValido(ObjetivoAutopiloto(tipo: "modelo", id: "hf:../etc/passwd")))
        #expect(!AlmacenApp.objetivoValido(ObjetivoAutopiloto(tipo: "motor", id: "/bin/sh -c ls")))
        #expect(!AlmacenApp.objetivoValido(ObjetivoAutopiloto(tipo: "otro", id: "acestep")))
        #expect(AlmacenApp.objetivo(desde: "rm -rf /", conocidos: ["hy4-flash"]) == nil)
        #expect(AlmacenApp.objetivo(desde: "hy4-flash", conocidos: ["hy4-flash"])?.id == "hy4-flash")
    }

    @Test("Solo un plan listo con huella pasa la guardia de aplicación")
    func confirmacionPlan() throws {
        let listo = try Fixture.decodificar(PlanAutopiloto.self, "plan_listo_real")
        let bloqueado = try Fixture.decodificar(PlanAutopiloto.self, "plan_bloqueado_real")
        #expect(listo.esAplicable)
        #expect(!bloqueado.esAplicable)
    }
}

@Suite("Correlación por Runner real", .estadoDePruebaPropio)
struct RunnerOperacionTests {
    // Temporal del arnés (TMPDIR de la ejecución); nunca una ruta fija de un volumen.
    private static let tmpArnes = LimpiezaTemporalPruebas.base.resolvingSymlinksInPath().path
    /// Runner real contra el CLI, con HOME, estado y temporales aislados por prueba.
    struct EntornoPrueba {
        let runner: BackendProcessRunner
        let raiz: URL
        let raizBackend: URL

        func limpiar() {
            for carpeta in [raiz, raizBackend] {
                let gestor = FileManager.default
                guard gestor.fileExists(atPath: carpeta.path) else { continue }
                do {
                    try gestor.removeItem(at: carpeta)
                } catch {
                    if gestor.fileExists(atPath: carpeta.path) {
                        Issue.record("No se pudo retirar el entorno temporal: \(error)")
                    }
                }
            }
        }
    }

    /// Par (biblioteca, CLI) del gestor, resuelto por el ayudante compartido del backend del repo o de la fusión.
    nonisolated static func cliYBiblioteca() -> (biblioteca: String, binario: URL)? {
        guard let (paquete, carpetaBinarios) = EntornoRealServidorMotor.paqueteDelGestor() else { return nil }
        let biblioteca = URL(fileURLWithPath: paquete, isDirectory: true).deletingLastPathComponent().path
        let binario = URL(fileURLWithPath: carpetaBinarios, isDirectory: true)
            .appendingPathComponent("modelos-control")
        return (biblioteca, binario)
    }

    static func entornoDePrueba() throws -> EntornoPrueba {
        let entorno = ProcessInfo.processInfo.environment
        let cli = try #require(cliYBiblioteca(), "sin CLI del gestor en el repo o la fusión")
        let raiz = URL(fileURLWithPath: entorno["R5_09_TMP_ROOT"] ?? tmpArnes, isDirectory: true)
            .appendingPathComponent("runner-operacion-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        var entornoPrueba = entorno
        entornoPrueba["GESTOR_LIB"] = cli.biblioteca
        let raizBackend = URL(fileURLWithPath: entorno["R5_09_PRUEBA_ROOT"] ?? "\(tmpArnes)/pruebas-gestor", isDirectory: true)
            .appendingPathComponent("r509-runner-\(UUID().uuidString)", isDirectory: true)
        entornoPrueba["GESTOR_PRUEBA"] = raizBackend.path
        entornoPrueba["BRIDA_TMP"] = tmpArnes
        entornoPrueba["HOME"] = raiz.appendingPathComponent("home").path
        try FileManager.default.createDirectory(at: raizBackend, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: entornoPrueba["HOME"]!, withIntermediateDirectories: true)
        let runner = BackendProcessRunner(configuracion: .init(
            binario: cli.binario, entornoBase: entornoPrueba, raizTrabajo: raiz,
            reenviaAislamientoPrueba: true))
        return EntornoPrueba(runner: runner, raiz: raiz, raizBackend: raizBackend)
    }

    @Test("diagnóstico → plan → resultado conserva el id del backend",
          .disabled(if: RunnerOperacionTests.cliYBiblioteca() == nil,
                    "sin CLI del gestor (repo, FUSION_LIB/FUSION_CONTROL o fusión)"))
    func cadenaReal() async throws {
        let prueba = try Self.entornoDePrueba()
        defer { prueba.limpiar() }
        let runner = prueba.runner
        let objetivo = ObjetivoAutopiloto(tipo: "motor", id: "r509-inexistente")
        let diagnostico = try await runner.ejecutar(
            .autopilotoDiagnosticar,
            jsonStdin: try EntradaDiagnosticarAutopiloto(objetivo: objetivo).datosJSON())
        let primera = try #require(try JSONSerialization.jsonObject(with: diagnostico.datos) as? [String: Any])
        let operacionId = try #require(primera["operacion_id"] as? String)
        #expect(operacionId.range(of: "^[0-9a-f]{16}$", options: .regularExpression) != nil)

        let plan = try await runner.ejecutar(
            .autopilotoPlan,
            jsonStdin: try EntradaPlanAutopiloto(objetivo: objetivo, operacionId: operacionId).datosJSON())
        let segunda = try #require(try JSONSerialization.jsonObject(with: plan.datos) as? [String: Any])
        #expect(segunda["operacion_id"] as? String == operacionId)

        let resultado = try await runner.ejecutar(
            .autopilotoEjecutar,
            jsonStdin: try EntradaEjecutarAutopiloto(
                planId: "r509-plan-inexistente", huella: "sha256:no-validada",
                firma: DatosFirmaBrida(fecha: "1970-01-01T00:00:00Z", nonce: "nonce-r509-0001", valor: "Zg=="),
                operacionId: operacionId).datosJSON())
        let tercera = try #require(try JSONSerialization.jsonObject(with: resultado.datos) as? [String: Any])
        #expect(tercera["operacion_id"] as? String == operacionId)
        #expect(tercera["error"] != nil)
    }

    @Test("la cadena de descargas envía el id de la operación y el CLI lo devuelve",
          .disabled(if: RunnerOperacionTests.cliYBiblioteca() == nil,
                    "sin CLI del gestor (repo, FUSION_LIB/FUSION_CONTROL o fusión)"))
    func descargasCadenaReal() async throws {
        let prueba = try Self.entornoDePrueba()
        defer { prueba.limpiar() }
        let operacionId = "0123456789abcdef"
        let firma = DatosFirmaBrida(fecha: "1970-01-01T00:00:00Z", nonce: "nonce-r509-0002", valor: "Zg==")
        let cuerpo = try ConfirmacionPlanEntrada(huella: "sha256:no-validada", firma: firma,
                                                 operacionId: operacionId).datosJSON()
        let respuesta = try await prueba.runner.ejecutar(.planEjecutar("r509-plan-inexistente"), jsonStdin: cuerpo)
        let json = try #require(try JSONSerialization.jsonObject(with: respuesta.datos) as? [String: Any])
        #expect(json["operacion_id"] as? String == operacionId)
        #expect(json["error"] != nil)
    }
}

@Suite("Vigilancia de ACE Music", .estadoDePruebaPropio)
struct VigilanciaTests {
    @Test("Sin pesos verificados solo hay vigilancia; con `motores-descubrir` disponible ofrece plan")
    func vigilancia() throws {
        let vacio = try Fixture.decodificar(RespuestaMotoresDescubrir.self, "muestra_motores_descubrir")
        let entradas = AlmacenNovedadesMotores.vigilancia(vacio)
        #expect(entradas.count == 2)
        #expect(entradas.first?.nombre == "ACE Music v1 Flash")
        #expect(entradas.first?.disponible == false)
        #expect(entradas.first?.motivo.contains("Sin pesos publicados") == true)
    }
}
