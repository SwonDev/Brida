//
//  MotoresInstalacionTests.swift — allowlist, huella y job `motor instalar`
//
//  La confirmación se comprueba sobre el JSON real enviado por stdin: debe ser
//  la propuesta íntegra con `confirmado=true` y la misma huella. Ninguna
//  prueba ejecuta una instalación ni toca `~/AI/runtimes`.
//

import Foundation
import GestorModelosCore
import Synchronization
import Testing
@testable import GestorModelos

@Suite("Motores: instalación de `motor instalar` y allowlist", .serialized, .estadoDePruebaPropio)
@MainActor
struct MotoresInstalacionTests {
    private func objetoPropuesta() throws -> [String: Any] {
        try Fixture.objeto("motor_propuesta")
    }

    private func almacen(_ registro: RegistroMotores,
                         respuesta: @escaping @Sendable (OrdenBackend) throws -> Data) -> AlmacenInstalacionMotor {
        AlmacenInstalacionMotor(
            ejecutor: MotoresDoble.respuesta(registro: registro, respuesta: respuesta),
            firmador: FirmadorFalsoBrida()
        )
    }

    @Test("Los verbos exactos pasan y la forma con espacio sigue denegada")
    func allowlist() throws {
        #expect(OrdenBackend(argv: ["uso", "--json"]) == .uso)
        #expect(OrdenBackend(argv: ["motor-instalar", "sd-cpp", "--json"])
                == .motorInstalarPropuesta("sd-cpp"))
        #expect(OrdenBackend(argv: ["motor-instalar", "confirmar", "--json-stdin"])
                == .motorInstalarConfirmar)
        #expect(OrdenBackend(argv: ["motor-instalar", "estado", "job-1", "--json"])
                == .motorInstalarEstado("job-1"))
        #expect(OrdenBackend(argv: ["motor-instalar", "cancelar", "job-1", "--json"])
                == .motorInstalarCancelar("job-1"))
        #expect(OrdenBackend(argv: ["motor", "instalar", "sd-cpp", "--json"]) == nil)
        #expect(OrdenBackend.uso.argumentos == ["uso", "--json"])
        #expect(OrdenBackend.uso.usaContratoComun)
    }

    @Test("La propuesta real se muestra sin mutar y exige confirmación ligada")
    func propuestaYConfirmacion() async throws {
        let registro = RegistroMotores()
        let original = try objetoPropuesta()
        let instalacion = almacen(registro) { _ in try Fixture.datos("motor_propuesta") }

        await instalacion.preparar("sd-cpp")
        #expect(instalacion.fase == .preparado)
        let propuesta = try #require(instalacion.propuesta)
        #expect(propuesta.estado == "preparado")
        #expect(propuesta.confirmacion?.huella != nil)
        #expect(propuesta.destino?.ruta?.contains("/AI/runtimes/") == true)
        #expect(propuesta.destino?.stagingNvme == false)
        #expect(propuesta.compilacion?.maxJobs == 2)
        #expect(propuesta.prueba?.turnoSeparado == true)

        await instalacion.confirmar(confirmacion: .trasClicExplicito(
            accion: AccionFirmableBrida.motorInstalar.rawValue,
            huella: try #require(instalacion.propuesta?.confirmacion?.huella)
        ))
        let ordenes = registro.snapshot().ordenes
        #expect(ordenes == [.motorInstalarPropuesta("sd-cpp"), .motorInstalarConfirmar])
        let stdin = try #require(registro.snapshot().stdin.first)
        let enviado = try #require(try JSONSerialization.jsonObject(with: stdin) as? [String: Any])
        let confirmacion = try #require(enviado["confirmacion"] as? [String: Any])
        #expect(confirmacion["confirmado"] as? Bool == true)
        #expect(confirmacion["huella"] as? String == propuesta.confirmacion?.huella)
        #expect((confirmacion["firma"] as? [String: Any])?["algoritmo"] as? String == "ecdsa-p256-sha256")
        #expect(enviado["estado"] as? String == original["estado"] as? String)
        #expect(enviado["sha256_esperado"] as? String == original["sha256_esperado"] as? String)
        #expect(enviado["origen_oficial"] as? String == original["origen_oficial"] as? String)
        #expect(instalacion.fase == .ejecutando)
        instalacion.detenerObservador()
    }

    @Test("El progreso y la vuelta atrás llegan con el job; la cancelación es bajo demanda")
    func progresoYCancelacion() async throws {
        let registro = RegistroMotores()
        var objeto = try objetoPropuesta()
        objeto["job_id"] = "job-b9-1"
        objeto["estado"] = "probando"
        objeto["paso"] = "probando en turno separado"
        objeto["cancelable"] = true
        objeto["progreso"] = ["fases": ["descargando", "verificando", "probando"],
                              "pasos": ["hash verificado", "prueba real en curso"]]
        let datos = try Fixture.datos(objeto)
        let instalacion = almacen(registro) { _ in datos }

        await instalacion.preparar("sd-cpp")
        await instalacion.confirmar(confirmacion: .trasClicExplicito(
            accion: AccionFirmableBrida.motorInstalar.rawValue,
            huella: try #require(instalacion.propuesta?.confirmacion?.huella)
        ))
        await instalacion.consultar()
        #expect(instalacion.job?.estado == "probando")
        #expect(instalacion.job?.progreso?.fases == ["descargando", "verificando", "probando"])
        #expect(instalacion.job?.paso == "probando en turno separado")
        #expect(registro.snapshot().ordenes.contains(.motorInstalarEstado("job-b9-1")))

        objeto["estado"] = "cancelado"
        objeto["cancelable"] = false
        let cancelada = try Fixture.datos(objeto)
        var enCurso = objeto
        enCurso["estado"] = "probando"
        enCurso["cancelable"] = true
        let datosEnCurso = try Fixture.datos(enCurso)
        let registro2 = RegistroMotores()
        let instalacion2 = almacen(registro2) { orden in
            if case .motorInstalarCancelar = orden { return cancelada }
            return datosEnCurso
        }
        await instalacion2.preparar("sd-cpp")
        await instalacion2.confirmar(confirmacion: .trasClicExplicito(
            accion: AccionFirmableBrida.motorInstalar.rawValue,
            huella: try #require(instalacion2.propuesta?.confirmacion?.huella)
        ))
        await instalacion2.cancelar()
        #expect(instalacion2.job?.estado == "cancelado")
        #expect(instalacion2.fase == .terminal)
        instalacion.detenerObservador()
        instalacion2.detenerObservador()
    }

    @Test("Una segunda preparación mientras la primera corre no pide otra propuesta")
    func prepararNoSeDuplica() async throws {
        let datos = try Fixture.datos("motor_propuesta")
        let ejecutor = EjecutorRetenido(respuesta: { _ in datos })
        let instalacion = AlmacenInstalacionMotor(ejecutor: ejecutor, firmador: FirmadorFalsoBrida())

        let primera = Task { await instalacion.preparar("sd-cpp") }
        await ejecutor.esperarRetenida()
        await instalacion.preparar("sd-cpp")
        #expect(ejecutor.todas() == [.motorInstalarPropuesta("sd-cpp")])
        ejecutor.liberarRetenida()
        await primera.value
        #expect(instalacion.fase == .preparado)
    }

    @Test("Cerrar la hoja y abrir otro motor enseña el segundo, aunque el primero conteste después", arguments: [true, false])
    func otroMotorSustituyeAlPrimero(cierra: Bool) async throws {
        let primero = try Fixture.datos("motor_propuesta")
        var otro = try objetoPropuesta()
        otro["motor"] = "ds4"
        let segundo = try Fixture.datos(otro)
        let ejecutor = EjecutorRetenido(retener: { $0 == .motorInstalarPropuesta("sd-cpp") },
                                        respuesta: { $0 == .motorInstalarPropuesta("ds4") ? segundo : primero })
        let instalacion = AlmacenInstalacionMotor(ejecutor: ejecutor, firmador: FirmadorFalsoBrida())
        let lenta = Task { await instalacion.preparar("sd-cpp") }
        await ejecutor.esperarRetenida()
        if cierra { instalacion.cerrar() }
        await instalacion.preparar("ds4")
        #expect(instalacion.propuesta?.motor == "ds4")
        ejecutor.liberarRetenida()
        await lenta.value
        #expect(instalacion.propuesta?.motor == "ds4")
        #expect(instalacion.fase == .preparado)
    }

    @Test("Con la hoja cerrada, una propuesta que llega tarde no se queda puesta")
    func propuestaTardiaTrasCerrar() async throws {
        let datos = try Fixture.datos("motor_propuesta")
        let ejecutor = EjecutorRetenido(respuesta: { _ in datos })
        let instalacion = AlmacenInstalacionMotor(ejecutor: ejecutor, firmador: FirmadorFalsoBrida())
        let lenta = Task { await instalacion.preparar("sd-cpp") }
        await ejecutor.esperarRetenida()
        instalacion.cerrar()
        ejecutor.liberarRetenida()
        await lenta.value
        #expect(instalacion.propuesta == nil)
        #expect(instalacion.fase == .inactivo)
    }

    @Test("Un segundo clic en solicitar cancelación mientras corre no envía otra orden")
    func cancelarNoSeDuplica() async throws {
        var objeto = try objetoPropuesta()
        objeto["job_id"] = "job-b9-1"
        objeto["estado"] = "probando"
        objeto["cancelable"] = true
        let enCurso = try Fixture.datos(objeto)
        var cancelada = objeto
        cancelada["estado"] = "cancelado"
        cancelada["cancelable"] = false
        let datosCancelada = try Fixture.datos(cancelada)
        let ejecutor = EjecutorRetenido(retener: { orden in
            if case .motorInstalarCancelar = orden { return true }
            return false
        }, respuesta: { orden in
            if case .motorInstalarCancelar = orden { return datosCancelada }
            return enCurso
        })
        let instalacion = AlmacenInstalacionMotor(ejecutor: ejecutor, firmador: FirmadorFalsoBrida())
        await instalacion.preparar("sd-cpp")
        await instalacion.confirmar(confirmacion: .trasClicExplicito(
            accion: AccionFirmableBrida.motorInstalar.rawValue,
            huella: try #require(instalacion.propuesta?.confirmacion?.huella)
        ))
        instalacion.detenerObservador()

        let primera = Task { await instalacion.cancelar() }
        await ejecutor.esperarRetenida()
        await instalacion.cancelar()
        let cancelaciones = ejecutor.todas().filter {
            if case .motorInstalarCancelar = $0 { return true }
            return false
        }
        #expect(cancelaciones == [.motorInstalarCancelar("job-b9-1")])
        ejecutor.liberarRetenida()
        await primera.value
        #expect(instalacion.fase == .terminal)
        #expect(instalacion.job?.estado == "cancelado")
    }
}
