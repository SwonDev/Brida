//
//  DescargasEjecucionTests.swift — confirmación, `plan ejecutar` y cancelación
//

import Foundation
import GestorModelosCore
@testable import GestorModelos
import Testing

@Suite("Ejecución y cancelación segura", .serialized, .estadoDePruebaPropio)
struct DescargasEjecucionTests {
    nonisolated private static func respuesta(_ orden: OrdenBackend, por defecto: String) -> Result<RespuestaRunner, RunnerError> {
        switch orden {
        case .descargas: return respuestaFixture(orden, "cola_exito")
        case .planEjecutar, .ejecutarPlan, .trabajoEstado, .trabajoCancelar:
            return respuestaFixture(orden, "ejecucion_exito")
        case .planificar: return respuestaFixture(orden, "plan_exito")
        case .trabajoIniciar: return respuestaFixture(orden, "trabajo_exito")
        default: return respuestaFixture(orden, defecto)
        }
    }

    private static func almacen(_ registro: RegistroDescargas) -> AlmacenDescargas {
        AlmacenDescargas(cliente: BackendCliente(
            ejecutor: EjecutorDescargas(registro: registro, responder: { Self.respuesta($0, por: "") })),
            firmador: FirmadorFalsoBrida())
    }

    /// Fixture de `planificar` + `huella` SINTÉTICA (la fixture real aún no la trae):
    /// marca de prueba.
    nonisolated static let huellaSintetica = "huella-sintetica-backend-0001"

    nonisolated private static func plan(huella: String? = huellaSintetica) throws -> RespuestaPlan {
        var objeto = try Fixture.objeto("plan_exito")
        if let huella { objeto["huella"] = huella }
        return try JSONDecoder().decode(RespuestaPlan.self, from: Fixture.datos(objeto))
    }

    @Test("Registrar un plan conserva la huella del backend sin ejecutar nada")
    func registrarSinEjecutar() async throws {
        let registro = RegistroDescargas()
        let store = Self.almacen(registro)
        let plan = try Self.plan()
        store.registrarPlan(plan, titulo: "Qwen")
        store.registrarPlan(plan, titulo: "Qwen")
        #expect(store.planes.count == 1)
        #expect(store.planes.first?.huella == Self.huellaSintetica)
        #expect(store.planes.first?.puedeConfirmar == true)
        let ordenes = await registro.instantanea()
        #expect(ordenes.isEmpty)
    }

    @Test("Confirmar ejecuta `plan ejecutar`, expone job y propagación desconocida")
    func confirmarEjecutaB8() async throws {
        let registro = RegistroDescargas()
        let store = Self.almacen(registro)
        let plan = try Self.plan()
        store.registrarPlan(plan)
        await store.confirmarYEjecutar("plan-4d21", confirmacion: .trasClicExplicito(
            accion: AccionFirmableBrida.planEjecutar.rawValue, huella: try #require(plan.huella)
        ))
        let ordenes = await registro.instantanea()
        #expect(ordenes.first == .planEjecutar("plan-4d21"))
        #expect(ordenes.contains(.descargas))
        #expect(store.ejecucion?.jobId == "desc-91")
        #expect(store.ejecucion?.propagacion.estado == .desconocido)
        #expect(store.ejecucion?.propagacion.iniciadaPorApp == false)
        #expect(store.errorAccion == nil)
    }

    @Test("Cancelar se rechaza en etapa no segura y se permite si el backend lo dice")
    func cancelarSeguro() async throws {
        let registro = RegistroDescargas()
        let store = Self.almacen(registro)
        var objeto = try Fixture.objeto("ejecucion_exito")
        objeto["cancelable"] = false
        store.ejecucion = try JSONDecoder().decode(
            RespuestaEjecucion.self, from: Fixture.datos(objeto))
        await store.cancelar()
        #expect(store.errorAccion == "No se puede cancelar en esta etapa.")
        var ordenes = await registro.instantanea()
        #expect(!ordenes.contains(.trabajoCancelar("desc-91")))

        store.ejecucion = try Fixture.decodificar(RespuestaEjecucion.self, "ejecucion_exito")
        await store.cancelar()
        ordenes = await registro.instantanea()
        #expect(ordenes.contains(.trabajoCancelar("desc-91")))
    }

    @Test("Reanudar vuelve a preparar el plan pero no ejecuta `plan ejecutar`")
    func reanudarSinEjecutar() async throws {
        let registro = RegistroDescargas()
        let store = Self.almacen(registro)
        let plan = try Self.plan()
        store.registrarPlan(plan)
        await store.reanudar("plan-4d21")
        let ordenes = await registro.instantanea()
        #expect(ordenes == [.planificar(entrada: AlmacenDescargas.entrada(desde: plan).json)])
        // El doble devuelve el mismo plan_id: registrarPlan lo sustituye (un plan, una huella).
        #expect(store.planes.count == 1)
        #expect(store.planes.first?.estado == .pendiente)
        #expect(!ordenes.contains(.planEjecutar("plan-4d21")))
    }

    @Test("Verificar hash lanza el trabajo sin descargas reales")
    func verificarHash() async throws {
        let registro = RegistroDescargas()
        let store = Self.almacen(registro)
        store.jobSeleccionado = "desc-91"
        await store.verificarHash()
        let ordenes = await registro.instantanea()
        #expect(ordenes == [.trabajoIniciar])
        #expect(store.verificacion?.jobId == "37d4b22e")
        #expect(!ordenes.contains(.planEjecutar("plan-4d21")))
    }
}
