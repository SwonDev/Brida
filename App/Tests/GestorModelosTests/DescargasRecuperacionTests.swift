//
//  DescargasRecuperacionTests.swift — descargas sin callejón sin salida
//
//  Una descarga no puede morir en «Fallida» sin salida. Tres comportamientos,
//  una prueba por comportamiento:
//  (a) un fallo transitorio se reintenta solo, dentro de plazo y con estado
//      visible («Reintentando n de m»), antes de declarar la descarga fallida;
//  (b) un formato que ningún motor instalado puede servir: el mensaje nombra
//      qué se necesita y ofrece la acción que lo resuelve;
//  (c) un modelo restringido de Hugging Face (403) espera la acción de la
//      persona: abrir la página del modelo, aceptar y reintentar.
//
//  NUNCA se ejecuta una descarga ni un plan real: el ejecutor es un doble que devuelve
//  fixtures de `planificar`, `descargas` y `plan ejecutar`. Las confirmaciones las valida
//  el firmador falso.
//

import Foundation
import GestorModelosCore
@testable import GestorModelos
import Testing

@Suite("Descargas sin callejón sin salida", .serialized, .estadoDePruebaPropio)
struct DescargasRecuperacionTests {
    // MARK: - Dobles y fixtures

    /// Fixture real leída del disco: la cola de ContratosReales no siempre está
    /// en el bundle de pruebas (mismo patrón que FlujoChatearModeloTests).
    nonisolated private static func datosFixture(_ nombre: String) throws -> Data {
        let base = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let contrato = base.appendingPathComponent("Fixtures/ContratosReales/\(nombre)")
        if FileManager.default.fileExists(atPath: contrato.path) { return try Data(contentsOf: contrato) }
        return try Data(contentsOf: base.appendingPathComponent("Fixtures/\(nombre)"))
    }

    /// Contador entre hilos: el responder del ejecutor es un cierre síncrono y
    /// necesita saber cuántas veces se le llamó.
    nonisolated private final class ContadorSeguro: @unchecked Sendable {
        private let cerradura = NSLock()
        private var valor = 0
        func siguiente() -> Int {
            cerradura.lock()
            defer { cerradura.unlock() }
            valor += 1
            return valor
        }
    }

    /// El inicializador del almacen es MainActor: la prueba lo construye en su
    /// propio contexto (el ejecutor doble, en cambio, es no aislado).
    private static func almacen(
        _ registro: RegistroDescargas,
        responder: @escaping @Sendable (OrdenBackend) -> Result<RespuestaRunner, RunnerError>
    ) -> AlmacenDescargas {
        AlmacenDescargas(cliente: BackendCliente(
            ejecutor: EjecutorDescargas(registro: registro, responder: responder)),
            firmador: FirmadorFalsoBrida())
    }

    /// Fixture de `planificar` + `huella` SINTÉTICA (la fixture real aún no la
    /// trae), con el motor que la prueba necesite.
    nonisolated static func plan(huella: String? = DescargasEjecucionTests.huellaSintetica,
                                 motor: [String: Any]? = nil) throws -> RespuestaPlan {
        var objeto = try Fixture.objeto("plan_exito")
        if let huella { objeto["huella"] = huella }
        if let motor { objeto["motor"] = motor }
        return try JSONDecoder().decode(RespuestaPlan.self, from: Fixture.datos(objeto))
    }

    /// El responder del ejecutor doble no lanza: un fixture ilegible se devuelve
    /// como contrato inválido, igual que hace `respuestaFixture`.
    nonisolated static func respuestaPlan(huella: String) -> Result<RespuestaRunner, RunnerError> {
        do {
            var objeto = try Fixture.objeto("plan_exito")
            objeto["huella"] = huella
            return .success(RespuestaRunner(orden: .planificar(entrada: ""), codigoSalida: 0,
                                            datos: try Fixture.datos(objeto)))
        } catch { return .failure(.contratoInvalido) }
    }

    /// Trabajo `plan ejecutar` fallido armado sobre la fixture real de descarga
    /// fallida.
    nonisolated static func salidaFallida(paso: String?,
                                          codigo: String = "descarga",
                                          mensaje: String = "la descarga o el alta no se completó; el paso trae el detalle") throws -> RespuestaEjecucion {
        var filas = try objetoFallido(paso: paso)
        filas["error"] = ["codigo": codigo, "mensaje": mensaje]
        return try JSONDecoder().decode(RespuestaEjecucion.self, from: Fixture.datos(filas))
    }

    nonisolated static func respuestaFallida(_ orden: OrdenBackend, paso: String?) -> Result<RespuestaRunner, RunnerError> {
        do {
            return .success(RespuestaRunner(orden: orden, codigoSalida: 1,
                                            datos: try Fixture.datos(objetoFallido(paso: paso))))
        } catch { return .failure(.contratoInvalido) }
    }

    nonisolated private static func objetoFallido(paso: String?) throws -> [String: Any] {
        guard var filas = try JSONSerialization.jsonObject(with: datosFixture("trabajo-estado-descarga-fallido.json")) as? [String: Any] else {
            throw FixtureError.faltaFixture("trabajo-estado-descarga-fallido.json")
        }
        // `paso` es requerido por el contrato: sin valor va a null, nunca falta.
        filas["paso"] = paso ?? NSNull()
        return filas
    }

    nonisolated static func respuestaCompletada(_ orden: OrdenBackend) -> Result<RespuestaRunner, RunnerError> {
        do {
            var objeto = try Fixture.objeto("ejecucion_exito")
            objeto["estado"] = "completado"
            return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: try Fixture.datos(objeto)))
        } catch { return .failure(.contratoInvalido) }
    }

    nonisolated static func respuestaAceptada(_ orden: OrdenBackend) -> Result<RespuestaRunner, RunnerError> {
        do {
            return .success(RespuestaRunner(orden: orden, codigoSalida: 0,
                                            datos: try Fixture.datos("ejecucion_exito")))
        } catch { return .failure(.contratoInvalido) }
    }

    /// Una fila de `descargas` de la cola fallida, en la forma en que la sirve
    /// el backend (con las claves requeridas del contrato; las que no constan
    /// van a null).
    nonisolated static func descargaFalla(estado: String, mensaje: String, entrada: String) throws -> Descarga {
        let objeto: [String: Any] = [
            "id": "job-fallo",
            "entrada": entrada,
            "resumen": "Modelo de prueba",
            "estado": estado,
            "mensaje": mensaje,
            "bytes_total": NSNull(),
            "bytes_hechos": NSNull(),
            "creado": "2026-12-06 10:00:00",
            "actualizado": "2026-12-06 10:00:05",
            "ident": NSNull(),
        ]
        return try JSONDecoder().decode(Descarga.self, from: try JSONSerialization.data(withJSONObject: objeto))
    }

    /// Espera a que acabe el reintento automático en marcha: planifica otra vez y, si el contenido es el mismo, ejecuta.
    private func reintento(de planId: String = "plan-4d21", en store: AlmacenDescargas) async throws {
        try await #require(store.tareasReintento[planId], "No hay ningún reintento en marcha").value
    }

    // MARK: - Clasificador de causa

    @Test("El clasificador distingue la licencia de HF, el formato sin motor y el fallo transitorio")
    func clasificadorDeCausa() throws {
        let denegado = try Self.salidaFallida(
            paso: "Hugging Face deniega el acceso (403): puede ser un modelo restringido que exige aceptar sus condiciones con la cuenta vinculada")
        let plan = try Self.plan(huella: nil)

        guard case let .licenciaHF(repo) = CausaFalloDescarga.de(salida: denegado, origen: "hf", plan: plan) else {
            Issue.record("El 403 con origen hf debía clasificar como licencia de HF")
            return
        }
        #expect(repo == "unsloth/Qwen3.8-27B-GGUF")

        // El mismo bloqueo desde otro origen no se atribuye a Hugging Face.
        #expect(CausaFalloDescarga.de(salida: denegado, origen: "civitai", plan: plan) == .transitoria)

        // El 403 también puede venir en el mensaje de error, no solo en el paso.
        let denegadoEnError = try Self.salidaFallida(paso: nil, mensaje: "Hugging Face deniega el acceso (403): modelo restringido")
        guard case .licenciaHF = CausaFalloDescarga.de(salida: denegadoEnError, origen: "hf", plan: plan) else {
            Issue.record("El 403 en el mensaje de error también es la licencia de HF")
            return
        }

        // Formato que ningún motor instalado puede servir (la fila de la captura).
        let sinMotor = try Self.salidaFallida(paso: "ningún motor instalado sabe servir el formato «desconocido»")
        guard case let .sinMotor(formato, formatoEsperado, motorId, motorInstalado, motorInstalable, repoSinMotor)
                = CausaFalloDescarga.de(salida: sinMotor, origen: "hf", plan: plan) else {
            Issue.record("El fallo de formato debía clasificar como sin motor")
            return
        }
        #expect(formato == "desconocido")
        #expect(formatoEsperado == "gguf")
        #expect(motorId == "llamacpp")
        #expect(motorInstalado == nil)
        #expect(motorInstalable == nil)
        #expect(repoSinMotor == "unsloth/Qwen3.8-27B-GGUF")

        // Un fallo de red vale la pena reintentarlo.
        let red = try Self.salidaFallida(paso: "se perdió la conexión con el servidor")
        #expect(CausaFalloDescarga.de(salida: red, origen: "hf", plan: plan) == .transitoria)
    }

    // MARK: - (a) Reintento automático de fallos transitorios

    @Test("Un fallo transitorio se reintenta solo, con estado visible, antes de declarar «Fallida»")
    func reintentoAutomaticoAntesDeFallida() async throws {
        let registro = RegistroDescargas()
        let sondajes = ContadorSeguro()
        let store = Self.almacen(registro) { orden in
            switch orden {
            case .planificar: return Self.respuestaPlan(huella: DescargasEjecucionTests.huellaSintetica)
            case .trabajoEstado:
                if sondajes.siguiente() == 1 {
                    return Self.respuestaFallida(orden, paso: "se perdió la conexión con el servidor")
                }
                return Self.respuestaCompletada(orden)
            case .planEjecutar: return Self.respuestaAceptada(orden)
            default: return respuestaFixture(orden, "cola_exito")
            }
        }
        store.esperaReintento = .milliseconds(20)
        store.registrarPlan(try Self.plan(), titulo: "Qwen")
        await store.confirmarYEjecutar("plan-4d21", confirmacion: .trasClicExplicito(
            accion: AccionFirmableBrida.planEjecutar.rawValue,
            huella: DescargasEjecucionTests.huellaSintetica))
        #expect(store.planes.first?.estado == .ejecutando("desc-91"))

        // Primer sondeo: fallo transitorio → estado visible de reintento, no «Fallida».
        _ = await store.consultarTrabajo(jobId: "desc-91")
        #expect(store.planes.first?.estado == .reintentando(intento: 1, de: 3))

        // Brida re-planifica y re-ejecuta sola: el contenido es el mismo (misma
        // huella), así que la confirmación que la persona ya dio cubre `plan
        // ejecutar`. El plan inicial se registró directo (sin `planificar`): el
        // único planificado es el del reintento automático.
        try await reintento(en: store)
        #expect(store.planes.first?.estado == .ejecutando("desc-91"))

        // El reintento tiene éxito: la descarga termina y nunca pasó por «Fallida».
        _ = await store.consultarTrabajo(jobId: "desc-91")
        #expect(store.planes.first?.estado == .completado)
        let ordenes = await registro.instantanea()
        #expect(ordenes.filter { if case .planificar = $0 { true } else { false } }.count == 1)
        #expect(ordenes.filter { if case .planEjecutar = $0 { true } else { false } }.count == 2)
    }

    @Test("Agotados los reintentos, la descarga queda «Fallida» con motivo visible")
    func agotamientoDeReintentos() async throws {
        let registro = RegistroDescargas()
        let store = Self.almacen(registro) { orden in
            switch orden {
            case .planificar: return Self.respuestaPlan(huella: DescargasEjecucionTests.huellaSintetica)
            case .trabajoEstado:
                return Self.respuestaFallida(orden, paso: "se pérdida la conexión con el servidor")
            case .planEjecutar: return Self.respuestaAceptada(orden)
            default: return respuestaFixture(orden, "cola_exito")
            }
        }
        store.maxIntentosReintento = 2
        store.esperaReintento = .milliseconds(10)
        store.registrarPlan(try Self.plan(), titulo: "Qwen")
        await store.confirmarYEjecutar("plan-4d21", confirmacion: .trasClicExplicito(
            accion: AccionFirmableBrida.planEjecutar.rawValue,
            huella: DescargasEjecucionTests.huellaSintetica))

        // Ejecución 1 falla → reintento 1 de 2.
        _ = await store.consultarTrabajo(jobId: "desc-91")
        #expect(store.planes.first?.estado == .reintentando(intento: 1, de: 2))
        try await reintento(en: store)
        #expect(store.planes.first?.estado == .ejecutando("desc-91"))

        // Ejecución 2 falla → reintento 2 de 2.
        _ = await store.consultarTrabajo(jobId: "desc-91")
        #expect(store.planes.first?.estado == .reintentando(intento: 2, de: 2))
        try await reintento(en: store)
        #expect(store.planes.first?.estado == .ejecutando("desc-91"))

        // Ejecución 3 falla → plazo agotado: «Fallida» con su motivo y sus salidas.
        _ = await store.consultarTrabajo(jobId: "desc-91")
        guard case let .fallido(motivo) = store.planes.first?.estado else {
            Issue.record("Agotados los reintentos, el plan debía quedar fallido y está en \(String(describing: store.planes.first?.estado))")
            return
        }
        #expect(motivo == "La descarga no se completó. Vuelve a intentarlo.")
        let ordenes = await registro.instantanea()
        #expect(ordenes.filter { if case .planEjecutar = $0 { true } else { false } }.count == 3)
    }

    // MARK: - (c) Modelo restringido (403): esperando la acción de la persona

    @Test("Un 403 espera la acción de la persona: abrir Hugging Face y reintentar tras aceptar")
    func licencia403EsperaAccionYReintento() async throws {
        let registro = RegistroDescargas()
        let sondajes = ContadorSeguro()
        let store = Self.almacen(registro) { orden in
            switch orden {
            case .planificar: return Self.respuestaPlan(huella: DescargasEjecucionTests.huellaSintetica)
            case .trabajoEstado:
                if sondajes.siguiente() == 1 {
                    return Self.respuestaFallida(
                        orden, paso: "Hugging Face deniega el acceso (403): puede ser un modelo restringido")
                }
                return Self.respuestaCompletada(orden)
            case .planEjecutar: return Self.respuestaAceptada(orden)
            default: return respuestaFixture(orden, "cola_exito")
            }
        }
        store.registrarPlan(try Self.plan(), titulo: "Qwen")
        await store.confirmarYEjecutar("plan-4d21", confirmacion: .trasClicExplicito(
            accion: AccionFirmableBrida.planEjecutar.rawValue,
            huella: DescargasEjecucionTests.huellaSintetica))

        // El 403 no es un fallo terminal: el plan espera la acción de la persona.
        _ = await store.consultarTrabajo(jobId: "desc-91")
        guard case let .esperandoAccion(.licenciaHF(repo)) = store.planes.first?.estado else {
            Issue.record("El 403 debía dejar el plan esperando la acción de la persona y está en \(String(describing: store.planes.first?.estado))")
            return
        }
        #expect(repo == "unsloth/Qwen3.8-27B-GGUF")

        // La salida: abrir la página del modelo en Hugging Face.
        #expect(PresentacionDescargas.urlHuggingFace(repo: repo)?.absoluteString
            == "https://huggingface.co/unsloth/Qwen3.8-27B-GGUF")
        // El mensaje nombra qué se necesita, sin jerga (el ya fijado por el flujo).
        #expect(PresentacionDescargas.mensajeEsperandoAccion(.licenciaHF(repo: repo))
            == ErrorLegible.causaLicenciaHF)

        // Tras aceptar las condiciones: reintentar. El contenido no cambió
        // (misma huella), así que `plan ejecutar` se lanza sin una confirmación
        // nueva.
        await store.reintentarEsperandoAccion("plan-4d21")
        #expect(store.planes.first?.estado == .ejecutando("desc-91"))
        _ = await store.consultarTrabajo(jobId: "desc-91")
        #expect(store.planes.first?.estado == .completado)
        let ordenes = await registro.instantanea()
        // El plan inicial se registró directo (sin `planificar`): el único
        // planificado es el del reintento tras aceptar la licencia.
        #expect(ordenes.filter { if case .planificar = $0 { true } else { false } }.count == 1)
        #expect(ordenes.filter { if case .planEjecutar = $0 { true } else { false } }.count == 2)
    }

    @Test("Si el contenido cambió tras el 403, el reintento no se autoejecuta: queda pendiente de confirmar")
    func huellaDistintaNoAutoejecuta() async throws {
        let registro = RegistroDescargas()
        let planeos = ContadorSeguro()
        let store = Self.almacen(registro) { orden in
            switch orden {
            case .planificar:
                // El planificado del reintento trae otra huella: el contenido
                // derivó. (El plan inicial se registra directo, sin
                // `planificar`.)
                let huella = planeos.siguiente() == 1
                    ? "huella-derivada-0002" : DescargasEjecucionTests.huellaSintetica
                return Self.respuestaPlan(huella: huella)
            case .trabajoEstado:
                return Self.respuestaFallida(
                    orden, paso: "Hugging Face deniega el acceso (403): puede ser un modelo restringido")
            case .planEjecutar: return Self.respuestaAceptada(orden)
            default: return respuestaFixture(orden, "cola_exito")
            }
        }
        store.registrarPlan(try Self.plan(), titulo: "Qwen")
        await store.confirmarYEjecutar("plan-4d21", confirmacion: .trasClicExplicito(
            accion: AccionFirmableBrida.planEjecutar.rawValue,
            huella: DescargasEjecucionTests.huellaSintetica))
        _ = await store.consultarTrabajo(jobId: "desc-91")
        guard case .esperandoAccion(.licenciaHF) = store.planes.first?.estado else {
            Issue.record("El 403 debía dejar el plan esperando la acción de la persona")
            return
        }

        // Reintento con contenido derivado: la confirmación vieja no lo cubre.
        await store.reintentarEsperandoAccion("plan-4d21")
        #expect(store.planes.first?.estado == .pendiente)
        #expect(store.planes.first?.huellaBackend == "huella-derivada-0002")
        let ordenes = await registro.instantanea()
        // Ningún `plan ejecutar` nuevo: la persona confirma el plan derivado antes
        // de ejecutar.
        #expect(ordenes.filter { if case .planEjecutar = $0 { true } else { false } }.count == 1)
    }

    // MARK: - (b) Formato que ningún motor puede servir

    @Test("Un formato sin motor deja el plan esperando acción y el mensaje nombra qué se necesita")
    func formatoSinMotorEsperaAccion() async throws {
        let registro = RegistroDescargas()
        let store = Self.almacen(registro) { orden in
            switch orden {
            case .planificar: return Self.respuestaPlan(huella: DescargasEjecucionTests.huellaSintetica)
            case .trabajoEstado:
                return Self.respuestaFallida(
                    orden, paso: "ningún motor instalado sabe servir el formato «desconocido»")
            case .planEjecutar: return Self.respuestaAceptada(orden)
            default: return respuestaFixture(orden, "cola_exito")
            }
        }
        // `id`, `version` e `instalado` son requeridos por el contrato del motor.
        let plan = try Self.plan(motor: ["id": "dflash", "version": "v1",
                                         "instalado": false, "instalable": true])
        store.registrarPlan(plan, titulo: "Qwen4 35B-A3B Dflash2")
        await store.confirmarYEjecutar("plan-4d21", confirmacion: .trasClicExplicito(
            accion: AccionFirmableBrida.planEjecutar.rawValue,
            huella: DescargasEjecucionTests.huellaSintetica))
        _ = await store.consultarTrabajo(jobId: "desc-91")

        guard case let .esperandoAccion(.sinMotor(formato, formatoEsperado, motorId, motorInstalado, motorInstalable, repo))
                = store.planes.first?.estado else {
            Issue.record("El fallo de formato debía dejar el plan esperando la acción de la persona y está en \(String(describing: store.planes.first?.estado))")
            return
        }
        #expect(formato == "desconocido")
        #expect(formatoEsperado == "gguf")
        #expect(motorId == "dflash")
        #expect(motorInstalado == false)
        #expect(motorInstalable == true)
        #expect(repo == "unsloth/Qwen3.8-27B-GGUF")

        // Motor instalable: el mensaje lo nombra y ofrece la ruta para instalarlo.
        let mensajeInstalable = PresentacionDescargas.mensajeEsperandoAccion(
            .sinMotor(formato: "desconocido", formatoEsperado: "gguf", motorId: "dflash",
                      motorInstalado: false, motorInstalable: true, repo: repo))
        #expect(mensajeInstalable.contains("dflash"))
        #expect(mensajeInstalable.contains("Motores"))
        #expect(mensajeInstalable.contains("gguf"))

        // Motor del plan ya instalado: decirlo y ofrecer el reintento.
        let mensajeInstalado = PresentacionDescargas.mensajeEsperandoAccion(
            .sinMotor(formato: "gguf", formatoEsperado: "gguf", motorId: "llamacpp",
                      motorInstalado: true, motorInstalable: nil, repo: nil))
        #expect(mensajeInstalado.contains("llamacpp"))
        #expect(mensajeInstalado.contains("reintenta"))

        // Sin motor en el plan: nombrar qué se necesita (motor o versión compatible).
        let mensajeNada = PresentacionDescargas.mensajeEsperandoAccion(
            .sinMotor(formato: nil, formatoEsperado: nil, motorId: nil,
                      motorInstalado: nil, motorInstalable: nil, repo: nil))
        #expect(mensajeNada.contains("motor"))
        #expect(mensajeNada.contains("versión"))
    }

    // MARK: - Filas de `descargas` de la cola (datos del backend,
    // reinterpretación en la app)

    @Test("Una fila de `descargas` fallida con causa accionable se muestra «Esperando tu acción» con su salida")
    func filaB5Reinterpretada() throws {
        // La fila de la captura: 403 de Hugging Face.
        let denegada = try Self.descargaFalla(
            estado: "fallo",
            mensaje: "Hugging Face deniega el acceso (403): puede ser un modelo restringido",
            entrada: "hf:Qwen/Qwen4-35B-A3B")
        let causa = try #require(PresentacionDescargas.reinterpretarFallo(denegada))
        #expect(causa.mensaje == ErrorLegible.causaLicenciaHF)
        #expect(causa.urlHuggingFace?.absoluteString == "https://huggingface.co/Qwen/Qwen4-35B-A3B")

        // La otra fila de la captura: formato que ningún motor sirve.
        let sinMotor = try Self.descargaFalla(
            estado: "fallido",
            mensaje: "ningún motor instalado sabe servir el formato «desconocido»",
            entrada: "hf:org/modelo-dflash")
        let causaSinMotor = try #require(PresentacionDescargas.reinterpretarFallo(sinMotor))
        #expect(causaSinMotor.mensaje.contains("motor"))
        #expect(causaSinMotor.urlHuggingFace?.absoluteString == "https://huggingface.co/org/modelo-dflash")

        // Un fallo transitorio no se reinterpret: sigue «Fallida» con su Asistente.
        let red = try Self.descargaFalla(estado: "fallido", mensaje: "se perdió la conexión", entrada: "hf:org/modelo")
        #expect(PresentacionDescargas.reinterpretarFallo(red) == nil)

        // Sin mensaje del backend no hay nada que reinterpretar.
        let sinMensaje = try Self.descargaFalla(estado: "fallo", mensaje: "", entrada: "hf:org/modelo")
        #expect(PresentacionDescargas.reinterpretarFallo(sinMensaje) == nil)
    }
}