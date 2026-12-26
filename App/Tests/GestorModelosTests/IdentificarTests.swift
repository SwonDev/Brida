//
//  IdentificarTests.swift — identificar un archivo local
//
//  Ninguna prueba ejecuta un trabajo real: el ejecutor doble responde con las
//  fixtures capturadas en GESTOR_PRUEBA aislado (red doble) y una respuesta
//  sintética marcada para importar completado. Solo se toca la memoria del
//  almacén, nunca disco ni red.
//
import Foundation
import GestorModelosCore
import Observation
import Testing
@testable import GestorModelos

@Suite("Identificar un archivo local", .serialized, .estadoDePruebaPropio)
@MainActor
struct IdentificarTests {

    // MARK: - Doble

    struct EjecutorIdentificarFalso: EjecutorBackend, Sendable {
        nonisolated let responder: @Sendable (OrdenBackend) -> Result<RespuestaRunner, RunnerError>

        func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
            return try responder(orden).get()
        }
    }

    /// Cliente cuyo doble responde con la fixture o el cuerpo que se le dé.
    private static nonisolated func cliente(
        _ responder: @escaping @Sendable (OrdenBackend) throws -> Data
    ) -> BackendCliente {
        BackendCliente(ejecutor: EjecutorIdentificarFalso(responder: { orden in
            do {
                return .success(RespuestaRunner(
                    orden: orden, codigoSalida: 0, datos: try responder(orden)))
            } catch {
                return .failure(.contratoInvalido)
            }
        }))
    }

    /// Barrera de observación: suspende hasta que cambie una propiedad leída
    /// por `objetivo`. La mutación del almacén es la que despierta la prueba,
    /// sin sondeo; el techo solo evita que un fallo deje la suite colgada.
    private func esperarCambio(
        techo: Double = 60, _ objetivo: @escaping @MainActor () -> Bool
    ) async -> Bool {
        let limite = Date.now.addingTimeInterval(techo)
        while !objetivo() {
            let restante = limite.timeIntervalSinceNow
            if restante <= 0 { return false }
            let senal = SeñalPrueba()
            withObservationTracking {
                _ = objetivo()
            } onChange: {
                senal.marcar()
            }
            // La mutación pudo ocurrir entre la comprobación y el registro.
            if objetivo() { senal.marcar() }
            _ = await senal.esperar(techo: restante)
        }
        return true
    }

    // MARK: - Fixtures reales (10)

    @Test("iniciar_aceptado: trabajo registrado con job, tipo y cancelable")
    func iniciarAceptadoReal() throws {
        let respuesta = try Fixture.decodificar(RespuestaIdentificarIniciar.self, "iniciar_aceptado")
        #expect(respuesta.aceptado)
        #expect(respuesta.jobId == "14789ce9")
        #expect(respuesta.tipo == "identificar")
        #expect(respuesta.cancelable == true)
        #expect(respuesta.error == .ninguno)
    }

    @Test("resultado_exito_hf: coincide exacto, con ficha y plan con huella")
    func resultadoExitoHF() throws {
        let estado = try Fixture.decodificar(EstadoIdentificar.self, "resultado_exito_hf")
        #expect(estado.estado == .completado)
        #expect(estado.jobId == "14789ce9")
        #expect(estado.resultado?.coincidencia == "exacta")
        #expect(estado.resultado?.referencia?.proveedor == "hf")
        #expect(estado.resultado?.referencia?.repo == "org/repo-GGUF")
        #expect(estado.resultado?.plan.huella.hasPrefix("sha256:") == true)
        #expect(estado.resultado?.plan.requiereConfirmacion == true)
        #expect(estado.resultado?.descripcion.familia == "qwen3")
        #expect(estado.resultado?.descripcion.cuantizacion == "Q4_K_M")
    }

    @Test("resultado_exito_civitai: coincide exacto, con ficha Civitai")
    func resultadoExitoCivitai() throws {
        let estado = try Fixture.decodificar(EstadoIdentificar.self, "resultado_exito_civitai")
        #expect(estado.estado == .completado)
        #expect(estado.resultado?.coincidencia == "exacta")
        #expect(estado.resultado?.referencia?.proveedor == "civitai")
        #expect(estado.resultado?.referencia?.versionId == "19123456")
        #expect(estado.resultado?.referencia?.modeloId == "1234")
    }

    @Test("resultado_sin_coincidencia: ninguna, con pistas y plan")
    func resultadoSinCoincidencia() throws {
        let estado = try Fixture.decodificar(EstadoIdentificar.self, "resultado_sin_coincidencia")
        #expect(estado.estado == .completado)
        #expect(estado.resultado?.coincidencia == "ninguna")
        #expect(estado.resultado?.referencia == nil)
        #expect(estado.resultado?.descripcion.pistasRepo.contains("org/repo-GGUF") == true)
        #expect(estado.resultado?.plan.acciones == ["enlazar", "mover"])
    }

    @Test("fallido_hash_no_coincide: fallido con motivo, sin resultado")
    func fallidoHashNoCoincide() throws {
        let estado = try Fixture.decodificar(EstadoIdentificar.self, "fallido_hash_no_coincide")
        #expect(estado.estado == .fallido)
        #expect(estado.resultado == nil)
        #expect(estado.progreso?.hechos == 273)
        #expect(estado.progreso?.total == 273)
        guard case let .fallo(codigo, _) = estado.error else {
            Issue.record("se esperaba un error .fallo")
            return
        }
        #expect(codigo == "hash_no_coincide")
    }

    @Test("error_entrada_ruta: error de entrada con motivo tipado")
    func errorEntradaRuta() throws {
        let respuesta = try Fixture.decodificar(RespuestaIdentificarIniciar.self, "error_entrada_ruta")
        #expect(!respuesta.aceptado)
        guard case let .fallo(codigo, mensaje) = respuesta.error else {
            Issue.record("se esperaba un error .fallo")
            return
        }
        #expect(codigo == "ruta")
        #expect(!mensaje.isEmpty)
    }

    @Test("importar_aceptado: trabajo registrado con job y cancelable")
    func importarAceptadoReal() throws {
        let respuesta = try Fixture.decodificar(RespuestaImportar.self, "importar_aceptado")
        #expect(respuesta.aceptado)
        #expect(respuesta.jobId == "0b8209c2")
        #expect(respuesta.tipo == "importar")
        #expect(respuesta.cancelable == true)
    }

    @Test("importar_error_confirmacion: error de confirmación con motivo")
    func importarErrorConfirmacion() throws {
        let respuesta = try Fixture.decodificar(RespuestaImportar.self, "importar_error_confirmacion")
        #expect(!respuesta.aceptado)
        guard case let .fallo(codigo, _) = respuesta.error else {
            Issue.record("se esperaba un error .fallo")
            return
        }
        #expect(codigo == "confirmacion")
    }

    @Test("importar_obsoleto: obsoleto (archivo cambió) con motivo")
    func importarObsoletoReal() throws {
        let respuesta = try Fixture.decodificar(RespuestaImportar.self, "importar_obsoleto")
        #expect(!respuesta.aceptado)
        #expect(respuesta.estado == .obsoleto)
        guard case let .fallo(codigo, _) = respuesta.error else {
            Issue.record("se esperaba un error .fallo")
            return
        }
        #expect(codigo == "obsoleto")
    }

    @Test("resultado_desde_fuera: sin coincidencia, con plan copiar")
    func resultadoDesdeFuera() throws {
        let estado = try Fixture.decodificar(EstadoIdentificar.self, "resultado_desde_fuera")
        #expect(estado.estado == .completado)
        #expect(estado.resultado?.coincidencia == "ninguna")
        #expect(estado.resultado?.referencia == nil)
        #expect(estado.resultado?.plan.acciones == ["copiar"])
        #expect(estado.resultado?.plan.huella.hasPrefix("sha256:") == true)
    }

    // MARK: - Store

    @Test("iniciar: registrado → resultado HF → fase listo con plan y huella")
    func iniciarYListo() async throws {
        let cliente = Self.cliente { orden in
            switch orden {
            case .identificar: return try Fixture.datos("iniciar_aceptado")
            case let .trabajoEstado(jobId) where jobId == "14789ce9":
                return try Fixture.datos("resultado_exito_hf")
            default: return try Fixture.datos("iniciar_aceptado")
            }
        }
        let store = AlmacenIdentificar(cliente: cliente)
        await store.iniciar(ruta: "/volumen-simulado/AI/pruebas-gestor/b22-fixture/q.gguf")
        #expect(await esperarCambio { store.fase == .listo }, "la fase debe llegar a listo")
        #expect(store.resultado?.coincidencia == "exacta")
        #expect(store.resultado?.plan.huella.hasPrefix("sha256:") == true)
        #expect(store.trabajo?.jobId == "14789ce9")
    }

    @Test("entrada rechazada: error de ruta deja fase error con motivo")
    func entradaRechazada() async throws {
        let cliente = Self.cliente { orden in
            switch orden {
            case .identificar: return try Fixture.datos("error_entrada_ruta")
            default: return try Fixture.datos("iniciar_aceptado")
            }
        }
        let store = AlmacenIdentificar(cliente: cliente)
        await store.iniciar(ruta: "/ruta/sin/permiso")
        #expect(store.fase == .error("solo archivos de DiscoTrabajo, Descargas, Escritorio o Documentos"))
        #expect(store.resultado == nil)
    }

    @Test("importar completa: aceptado → estado completado con destino y acción")
    func importarCompleta() async throws {
        let importarCompletado = """
            {"version_contrato": 1, "job_id": "0b8209c2", "tipo": "importar", "estado": "completado",
             "paso": "hecho", "resultado": {"destino": "/tmp/destino/otro.gguf", "accion": "enlazar"},
             "cancelable": false, "error": null}
            """
        let cliente = Self.cliente { orden in
            switch orden {
            case .identificar: return try Fixture.datos("iniciar_aceptado")
            case let .trabajoEstado(jobId) where jobId == "14789ce9":
                return try Fixture.datos("resultado_exito_hf")
            case let .trabajoEstado(jobId) where jobId == "0b8209c2":
                return Data(importarCompletado.utf8)
            case .identificarImportar: return try Fixture.datos("importar_aceptado")
            default: return try Fixture.datos("iniciar_aceptado")
            }
        }
        let store = AlmacenIdentificar(cliente: cliente, firmador: FirmadorFalsoBrida())
        await store.iniciar(ruta: "/volumen-simulado/AI/pruebas-gestor/b22-fixture/q.gguf")
        #expect(await esperarCambio { store.fase == .listo }, "la fase debe llegar a listo")
        let huella = try #require(store.plan?.huellasPorAccion["enlazar"])
        await store.importar(accion: "enlazar", confirmacion: .trasClicExplicito(
            accion: "identificar.importar.enlazar", huella: huella
        ))
        #expect(store.estadoImportar == .aceptado)
        #expect(await esperarCambio { store.estadoImportar == .completado },
                "la importación debe completarse")
        #expect(store.resultadoImportar?.destino == "/tmp/destino/otro.gguf")
        #expect(store.resultadoImportar?.accion == "enlazar")
    }

    @Test("importar sin huella: rechaza sin lanzar el trabajo")
    func importarSinHuella() async throws {
        let cliente = Self.cliente { _ in try Fixture.datos("iniciar_aceptado") }
        let store = AlmacenIdentificar(cliente: cliente)
        store.resultado = Self.resultadoConHuellaVacia()
        await store.importar(accion: "enlazar", confirmacion: nil)
        #expect(store.estadoImportar == .error("Faltan la huella de esa acción del plan o la acción del plan no está visible."))
    }

    @Test("importar con huella de plan pero sin huella de la acción: rechaza sin lanzar el trabajo")
    func importarSinHuellaDeAccion() async throws {
        let cliente = Self.cliente { _ in try Fixture.datos("iniciar_aceptado") }
        let store = AlmacenIdentificar(cliente: cliente)
        let plan = PlanImportacion(
            destino: "/volumen-simulado/AI/pruebas-gestor/locales/e9fda93bb0a5/q.gguf",
            acciones: ["enlazar"], destinoExiste: false,
            efectos: ["enlazar: q.gguf → destino"], siguiente: nil,
            huella: "sha256:huella-del-plan", huellasPorAccion: [:],
            requiereConfirmacion: true)
        let descripcion = DescripcionIdentificacion(
            formato: "gguf", arquitectura: "qwen3", familia: "qwen3",
            cuantizacion: "Q4_K_M", nombre: nil, tamano: nil, contexto: 32768,
            pistasRepo: ["org/repo-GGUF"])
        store.resultado = ResultadoIdentificacion(
            sha256: "e9fda93bb0a57d9383746f7d8173174254551d7ba6db5e138a6bfd24420ac670",
            bytes: 272, clase: "archivo", descripcion: descripcion,
            referencia: nil, coincidencia: "ninguna", plan: plan)
        await store.importar(accion: "enlazar", confirmacion: nil)
        #expect(store.estadoImportar == .error("Faltan la huella de esa acción del plan o la acción del plan no está visible."))
    }

    @Test("importar con acción oculta: rechaza sin lanzar el trabajo")
    func importarAccionOculta() async throws {
        let cliente = Self.cliente { _ in try Fixture.datos("iniciar_aceptado") }
        let store = AlmacenIdentificar(cliente: cliente)
        store.resultado = try Fixture.decodificar(EstadoIdentificar.self, "resultado_exito_hf").resultado
        await store.importar(accion: "copiar", confirmacion: nil)
        #expect(store.estadoImportar == .error("Faltan la huella de esa acción del plan o la acción del plan no está visible."))
    }

    /// Resultado de captura sin huella: plan con acciones pero sin huella.
    private static nonisolated func resultadoConHuellaVacia() -> ResultadoIdentificacion {
        let plan = PlanImportacion(
            destino: "/volumen-simulado/AI/pruebas-gestor/locales/e9fda93bb0a5/q.gguf",
            acciones: ["enlazar", "mover"],
            destinoExiste: false,
            efectos: ["enlazar: q.gguf → destino"],
            siguiente: nil,
            huella: "",
            huellasPorAccion: [:],
            requiereConfirmacion: true)
        let descripcion = DescripcionIdentificacion(
            formato: "gguf", arquitectura: "qwen3", familia: "qwen3",
            cuantizacion: "Q4_K_M", nombre: nil, tamano: nil, contexto: 32768,
            pistasRepo: ["org/repo-GGUF"])
        return ResultadoIdentificacion(
            sha256: "e9fda93bb0a57d9383746f7d8173174254551d7ba6db5e138a6bfd24420ac670",
            bytes: 272, clase: "archivo", descripcion: descripcion,
            referencia: nil, coincidencia: "ninguna", plan: plan)
    }
}
