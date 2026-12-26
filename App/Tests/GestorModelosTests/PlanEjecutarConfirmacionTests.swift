//
//  PlanEjecutarConfirmacionTests.swift — `plan ejecutar` solo con la huella del backend
//
//  La orden solo ejecuta si recibe por stdin exactamente
//  {"confirmacion":{"requerida":true,"huella":"<huella>","confirmado":true}} con la huella que
//  devolvió el backend. Dobles del ejecutor y huella SINTÉTICA: nunca se ejecuta un plan real.
//

import Foundation
import GestorModelosCore
@testable import GestorModelos
import Testing

/// Doble que imita al backend: solo «ejecuta» con la confirmación exacta y la huella vigente.
private struct EjecutorConfirmador: EjecutorBackend, Sendable {
    let registro: RegistroDescargas
    let huellaVigente: String

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        await registro.registrar(orden, stdin: jsonStdin)
        guard case .planEjecutar = orden else {
            return try respuestaFixture(orden, orden == .descargas ? "cola_exito" : "ejecucion_exito").get()
        }
        let cuerpo = jsonStdin.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        let conf = cuerpo?["confirmacion"] as? [String: Any]
        let firma = conf?["firma"] as? [String: Any]
        guard conf?["confirmado"] as? Bool == true, conf?["requerida"] as? Bool == true,
              firma?["algoritmo"] as? String == "ecdsa-p256-sha256",
              conf?["huella"] as? String == huellaVigente else {
            let sobre = #"{"version_contrato":1,"estado":"error","error":{"codigo":"confirmacion","mensaje":"huella no válida"}}"#
            let datos = Data(sobre.utf8)
            return RespuestaRunner(
                orden: orden, codigoSalida: 1, datos: datos,
                contrato: try JSONDecoder().decode(SobreContratoComun.self, from: datos))
        }
        return try respuestaFixture(orden, "ejecucion_exito").get()
    }
}

@Suite("Confirmación por huella del backend", .serialized, .estadoDePruebaPropio)
struct PlanEjecutarConfirmacionTests {
    private static let huella = DescargasEjecucionTests.huellaSintetica

    private static func almacen(_ registro: RegistroDescargas, huellaVigente: String = huella) -> AlmacenDescargas {
        AlmacenDescargas(cliente: BackendCliente(
            ejecutor: EjecutorConfirmador(registro: registro, huellaVigente: huellaVigente)),
            firmador: FirmadorFalsoBrida())
    }

    private static let firma = DatosFirmaBrida(
        fecha: "1970-01-01T00:00:00Z", nonce: "nonce-prueba-0001", valor: "Zg=="
    )

    private static func plan(huella: String?) throws -> RespuestaPlan {
        var objeto = try Fixture.objeto("plan_exito")
        if let huella { objeto["huella"] = huella }
        return try JSONDecoder().decode(RespuestaPlan.self, from: Fixture.datos(objeto))
    }

    @Test("`planificar` expone la huella del backend y su ausencia sigue decodificando")
    func dtoHuella() throws {
        #expect(try Self.plan(huella: Self.huella).huella == Self.huella)
        #expect(try Fixture.decodificar(RespuestaPlan.self, "plan_exito").huella == nil)
        var ejecucion = try Fixture.objeto("ejecucion_exito")
        ejecucion["huella"] = "huella-preparacion"
        let r = try JSONDecoder().decode(RespuestaEjecucion.self, from: Fixture.datos(ejecucion))
        #expect(r.huella == "huella-preparacion")
    }

    @Test("Sin huella no ejecuta nada ni lanza ninguna orden")
    func sinHuella() async throws {
        let registro = RegistroDescargas()
        let store = Self.almacen(registro)
        store.registrarPlan(try Self.plan(huella: nil))
        #expect(store.planes.first?.puedeConfirmar == false)
        await store.confirmarYEjecutar("plan-4d21", confirmacion: nil)
        #expect(await registro.instantanea().isEmpty)
        #expect(store.ejecucion == nil)
        #expect(store.errorAccion?.contains("huella") == true)

        // También el cliente, sin pasar por el almacén.
        let cliente = BackendCliente(ejecutor: EjecutorConfirmador(registro: registro, huellaVigente: Self.huella))
        await #expect(throws: ErrorBackend.self) {
            try await cliente.ejecutarPlan(planId: "plan-4d21", huella: nil, firma: Self.firma)
        }
        await #expect(throws: ErrorBackend.self) {
            try await cliente.ejecutarPlan(planId: "plan-4d21", huella: "", firma: Self.firma)
        }
        #expect(await registro.instantanea().isEmpty)
    }

    @Test("Con la huella del backend ejecuta y el stdin es exactamente el JSON esperado")
    func huellaCorrecta() async throws {
        let registro = RegistroDescargas()
        let store = Self.almacen(registro)
        store.registrarPlan(try Self.plan(huella: Self.huella))
        await store.confirmarYEjecutar("plan-4d21", confirmacion: .trasClicExplicito(
            accion: AccionFirmableBrida.planEjecutar.rawValue, huella: Self.huella
        ))
        #expect(store.errorAccion == nil)
        #expect(store.ejecucion?.jobId == "desc-91")
        let ordenes = await registro.instantanea()
        #expect(ordenes.first == .planEjecutar("plan-4d21"))
        let enviado = try #require(await registro.entradas().first.flatMap { $0 })
        let objeto = try #require(JSONSerialization.jsonObject(with: enviado) as? [String: Any])
        #expect(Set(objeto.keys) == ["version_contrato", "confirmacion"])
        let conf = try #require(objeto["confirmacion"] as? [String: Any])
        #expect(Set(conf.keys) == ["requerida", "huella", "confirmado", "firma"])
        #expect(conf["requerida"] as? Bool == true && conf["confirmado"] as? Bool == true)
        #expect(conf["huella"] as? String == Self.huella)
        #expect((conf["firma"] as? [String: Any])?["algoritmo"] as? String == "ecdsa-p256-sha256")
    }

    @Test("«Descargar» en la hoja confirma lo que enseña: un solo clic, con su huella; si falta algo, espera en Descargas")
    func descargarDeUnClic() async throws {
        let registro = RegistroDescargas()
        let store = Self.almacen(registro)
        await store.descargar(try Self.plan(huella: Self.huella), titulo: "Modelo")
        #expect(store.ejecucion?.jobId == "desc-91" && store.errorAccion == nil)
        #expect(await registro.instantanea().first == .planEjecutar("plan-4d21"))

        let vacio = RegistroDescargas()
        let espera = Self.almacen(vacio)
        await espera.descargar(try Self.plan(huella: nil), titulo: "Modelo")
        #expect(await vacio.instantanea().isEmpty)
        #expect(espera.planes.map(\.estado) == [.pendiente])
    }

    @Test("Un archivo que puede ejecutar código sin escaneo limpio no se descarga con un clic")
    func sinEscaneoNoSeDescarga() throws {
        func plan(formato: String, escaneo: String?) throws -> RespuestaPlan {
            var objeto = try Fixture.objeto("plan_exito")
            var archivos = try #require(objeto["archivos"] as? [[String: Any]])
            archivos[0]["formato"] = formato
            archivos[0]["pickle_scan"] = escaneo ?? NSNull()
            archivos[0]["virus_scan"] = escaneo ?? NSNull()
            objeto["archivos"] = archivos
            return try JSONDecoder().decode(RespuestaPlan.self, from: Fixture.datos(objeto))
        }
        #expect(HojaPlan.sePuedeDescargar(try plan(formato: "safetensors", escaneo: nil)))
        #expect(HojaPlan.sePuedeDescargar(try plan(formato: "ckpt", escaneo: "Success")))
        #expect(!HojaPlan.sePuedeDescargar(try plan(formato: "ckpt", escaneo: nil)))
        #expect(!HojaPlan.sePuedeDescargar(try plan(formato: "pt", escaneo: "Pending")))
    }

    @Test("Huella errónea: error «confirmacion» con mensaje claro y el plan no queda en curso")
    func huellaErronea() async throws {
        let registro = RegistroDescargas()
        let store = Self.almacen(registro, huellaVigente: "otra-huella")
        store.registrarPlan(try Self.plan(huella: Self.huella))
        await store.confirmarYEjecutar("plan-4d21", confirmacion: .trasClicExplicito(
            accion: AccionFirmableBrida.planEjecutar.rawValue, huella: Self.huella
        ))
        #expect(store.errorAccion == AlmacenDescargas.textoConfirmacionRechazada)
        #expect(store.ejecucion == nil)
        if case .fallido = store.planes.first?.estado {} else { Issue.record("el plan debía quedar fallido") }
        #expect(!(await registro.instantanea()).contains(.descargas))
    }

    @Test("El runner entrega la confirmación con version_contrato 1 solo a plan ejecutar")
    func stdinDelRunner() async throws {
        let doble = try DobleBackend()
        defer { doble.limpiar() }
        let runner = BackendProcessRunner(configuracion: doble.configuracion)
        let cuerpo = try ConfirmacionPlanEntrada(huella: Self.huella, firma: Self.firma).datosJSON()
        #expect(OrdenBackend.planEjecutar("p-1").usaStdinJSON)
        await #expect(throws: RunnerError.stdinNoEsJSON) {
            try await runner.ejecutar(.planEjecutar("p-1"), jsonStdin: Data(#"{"confirmacion":{}}"#.utf8))
        }
        let enviado = try #require(try JSONSerialization.jsonObject(with: cuerpo) as? [String: Any])
        #expect(enviado["version_contrato"] as? Int == 1)
        let respuesta = try await runner.ejecutar(.planEjecutar("p-1"), jsonStdin: cuerpo)
        let salida = try JSONDecoder().decode(SalidaDoble.self, from: respuesta.datos)
        #expect(salida.diagnostico.argv == ["plan", "ejecutar", "p-1", "--json"])
        #expect(salida.diagnostico.stdinBytes == cuerpo.count)
        // Sin cuerpo no hay ejecución; otras órdenes siguen exigiendo version_contrato.
        await #expect(throws: RunnerError.stdinNoEsJSON) { try await runner.ejecutar(.planEjecutar("p-1")) }
        await #expect(throws: RunnerError.stdinNoEsJSON) {
            try await runner.ejecutar(.trabajoIniciar, jsonStdin: Data(#"{"confirmacion":{}}"#.utf8))
        }
    }
}
