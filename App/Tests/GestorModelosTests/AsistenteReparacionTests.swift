//
//  AsistenteReparacionTests.swift — contrato, emisores y flujo de la hoja
//
//  Fixtures reales del backend aislado (diagnóstico y plan de «permisos»), y un
//  doble del ejecutor que comprueba que la app emite las tres formas cerradas,
//  firma la huella del plan y la de deshacer, y no aplica nada sin clic.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

final class RegistroReparacion: @unchecked Sendable {
    struct Llamada: Sendable, Equatable {
        let orden: OrdenBackend
        let stdin: Data?
    }

    nonisolated(unsafe) private let candado = NSLock()
    nonisolated(unsafe) private var llamadas: [Llamada] = []

    nonisolated func registrar(_ orden: OrdenBackend, _ stdin: Data?) {
        candado.withLock { llamadas.append(Llamada(orden: orden, stdin: stdin)) }
    }

    nonisolated func snapshot() -> [Llamada] {
        candado.withLock { llamadas }
    }
}

struct EjecutorReparacionDoble: EjecutorBackend, Sendable {
    let registro: RegistroReparacion
    let respuesta: @Sendable (OrdenBackend, Data?) throws -> RespuestaRunner

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        registro.registrar(orden, jsonStdin)
        return try respuesta(orden, jsonStdin)
    }
}

final class FirmadorReparacionDoble: FirmadorConfirmacionesBrida, @unchecked Sendable {
    struct Llamada: Sendable, Equatable {
        let accion: String
        let huella: String
        let autorizada: Bool
    }

    nonisolated(unsafe) private let candado = NSLock()
    nonisolated(unsafe) private var llamadas: [Llamada] = []

    nonisolated func snapshot() -> [Llamada] {
        candado.withLock { llamadas }
    }

    func claveLocal() async throws -> ClavePublicaFirmaBrida? { nil }
    func asegurarClave() async throws -> ClavePublicaFirmaBrida {
        throw ErrorFirmaBrida.claveNoDisponible
    }
    func crearClavePendiente() async throws -> ClavePublicaFirmaBrida {
        throw ErrorFirmaBrida.claveNoDisponible
    }
    func activarClavePendiente() async throws {}
    func activarClavePendiente(si huella: String) async throws -> Bool { false }
    func actualizarAccionesPermitidas(_ acciones: Set<String>) async {}
    func firmarRotacion(clavePublicaNueva: String, huellaClaveActual: String,
                        confirmacion: ConfirmacionHumana?) async throws -> DatosFirmaBrida {
        throw ErrorFirmaBrida.claveNoDisponible
    }

    func firmar(accion: String, huella: String, confirmacion: ConfirmacionHumana?) async throws
        -> DatosFirmaBrida
    {
        let autorizada = confirmacion?.autoriza(accion: accion, huella: huella) == true
        guard autorizada else { throw ErrorFirmaBrida.confirmacionHumanaAusente }
        candado.withLock {
            llamadas.append(Llamada(accion: accion, huella: huella, autorizada: autorizada))
        }
        return DatosFirmaBrida(fecha: "2026-12-01T05:00:00Z", nonce: "nonce-reparacion",
                               valor: Data(repeating: 7, count: 64).base64EncodedString())
    }
}

@Suite("Contrato de reparación", .serialized, .estadoDePruebaPropio)
struct AsistenteReparacionContratoTests {
    @Test("El diagnóstico real decodifica la instancia, su causa y su aviso")
    func diagnostico() throws {
        let valor = try Fixture.decodificar(RespuestaDiagnosticoAsistente.self,
                                            "diagnostico_permisos")
        #expect(valor.estado == "ok")
        #expect(valor.diagnosticos.count == 1)
        let instancia = try #require(valor.diagnosticos.first)
        #expect(instancia.codigo == "permisos")
        #expect(!instancia.causaProbable.isEmpty)
        #expect(instancia.id.hasPrefix("permisos:"))
        #expect(instancia.aviso?.accion?.hasPrefix("arreglar:") == true)
        #expect(valor.error == .ninguno)
    }

    @Test("El plan real es aplicable, trae pasos, deshace y comprobación")
    func plan() throws {
        let valor = try Fixture.decodificar(RespuestaPlanReparacionAsistente.self,
                                            "plan_permisos")
        #expect(valor.estado == "preparado")
        #expect(valor.esAplicable)
        #expect(valor.planId?.isEmpty == false)
        #expect(valor.huella?.hasPrefix("sha256:") == true)
        #expect(valor.pasos.map(\.accion) == ["permisos.corregir"])
        #expect(valor.deshace.map(\.accion) == ["permisos.restaurar"])
        #expect(valor.verificacion?.isEmpty == false)
        #expect(valor.reversible)
        #expect(valor.requiereConfirmacion)
        #expect(valor.error == .ninguno)
    }

    @Test("La aplicación real declara la verificación y una vuelta atrás disponible")
    func aplicado() throws {
        let valor = try Fixture.decodificar(RespuestaAplicarReparacionAsistente.self,
                                            "aplicado_permisos")
        #expect(valor.esExito)
        #expect(valor.aplicacionId?.isEmpty == false)
        #expect(valor.verificacion?.ok == true)
        #expect(valor.pasos.first?.ok == true)
        #expect(valor.deshacer?.sePuedeDeshacer == true)
        #expect(valor.deshacer?.pasos.map(\.accion) == ["permisos.restaurar"])
        #expect(valor.error == .ninguno)
    }

    @Test("El deshacer real llega en estado deshecho y con su comprobación")
    func deshecho() throws {
        let valor = try Fixture.decodificar(RespuestaAplicarReparacionAsistente.self,
                                            "deshecho_permisos")
        #expect(valor.esDeshecho)
        #expect(valor.verificacion?.ok == true)
        #expect(valor.error == .ninguno)
    }

    @Test("Los tres verbos están en la allowlist con sus formas exactas")
    func verbos() {
        #expect(OrdenBackend.asistenteDiagnosticar(nil).argumentos == ["diagnosticar", "--json"])
        #expect(OrdenBackend.asistenteDiagnosticar("permisos").argumentos
                == ["diagnosticar", "permisos", "--json"])
        #expect(OrdenBackend.asistentePlan("permisos:abc").argumentos
                == ["plan-reparacion", "permisos:abc", "--json-stdin"])
        #expect(OrdenBackend.asistenteAplicar("plan-1").argumentos
                == ["aplicar-reparacion", "plan-1", "--json-stdin"])
        #expect(!OrdenBackend.asistenteDiagnosticar(nil).usaStdinJSON)
        #expect(OrdenBackend.asistentePlan("x").usaStdinJSON)
        #expect(OrdenBackend.asistenteAplicar("x").usaStdinJSON)
        #expect(OrdenBackend.asistentePlan("x").limiteStdin == 16 * 1024)
        #expect(OrdenBackend.asistenteDiagnosticar(nil).tiempoMaximo == .seconds(120))
        #expect(OrdenBackend.asistenteAplicar("x").tiempoMaximo == .seconds(600))

        #expect(OrdenBackend(argv: ["diagnosticar", "--json"]) == .asistenteDiagnosticar(nil))
        #expect(OrdenBackend(argv: ["diagnosticar", "permisos", "--json"])
                == .asistenteDiagnosticar("permisos"))
        #expect(OrdenBackend(argv: ["plan-reparacion", "permisos:abc", "--json-stdin"])
                == .asistentePlan("permisos:abc"))
        #expect(OrdenBackend(argv: ["aplicar-reparacion", "plan-1", "--json-stdin"])
                == .asistenteAplicar("plan-1"))
        #expect(OrdenBackend(argv: ["plan-reparacion", "plan-1", "--json"]) == nil)
        #expect(OrdenBackend(argv: ["aplicar-reparacion", "", "--json-stdin"]) == nil)
    }

    @Test("La acción de firma del backend está declarada en la app")
    func firma() {
        #expect(AccionFirmableBrida.asistenteReparacion.rawValue == "asistente.reparacion")
        #expect(AccionFirmableBrida.nombresContrato.contains("asistente.reparacion"))
    }
}

@Suite("Flujo de la hoja", .serialized, .estadoDePruebaPropio)
@MainActor
struct AsistenteReparacionFlujoTests {
    private func esperar(_ condicion: @MainActor () -> Bool) async {
        for _ in 0..<300 {
            if condicion() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private func datos(_ nombre: String) throws -> Data {
        try Fixture.datos(nombre)
    }

    private func objeto(_ datos: Data?) throws -> [String: Any] {
        let datos = try #require(datos)
        return try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
    }

    @Test("Diagnóstico → plan → firma → comprobado → deshacer, con las huellas del backend")
    func flujoCompleto() async throws {
        let registro = RegistroReparacion()
        let firmador = FirmadorReparacionDoble()
        let diagnostico = try datos("diagnostico_permisos")
        let plan = try datos("plan_permisos")
        let aplicado = try datos("aplicado_permisos")
        let deshecho = try datos("deshecho_permisos")
        let planDTO = try JSONDecoder().decode(RespuestaPlanReparacionAsistente.self, from: plan)
        let aplicadoDTO = try JSONDecoder().decode(RespuestaAplicarReparacionAsistente.self, from: aplicado)
        let planId = try #require(planDTO.planId)
        let aplicacionId = try #require(aplicadoDTO.aplicacionId)

        let ejecutor = EjecutorReparacionDoble(registro: registro) { orden, stdin in
            switch orden {
            case .asistenteDiagnosticar("permisos"):
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: diagnostico)
            case .asistentePlan("permisos:4eda1f037c4f6780"):
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: plan)
            case .asistenteAplicar(let id) where id == planId:
                _ = stdin
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: aplicado)
            case .asistenteAplicar(let id) where id == aplicacionId:
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: deshecho)
            default:
                throw DobleAlmacenError.sinRespuesta(orden)
            }
        }
        let almacen = AlmacenReparacionAsistente(
            cliente: BackendCliente(ejecutor: ejecutor), firmador: firmador)
        var cambios = 0
        almacen.alCambiar = { cambios += 1 }
        almacen.abrir(codigo: "permisos")
        await esperar { almacen.fase == .plan }
        #expect(almacen.fase == .plan)
        #expect(almacen.plan?.planId == planId)
        #expect(firmador.snapshot().isEmpty, "no se firma al preparar el plan")

        await almacen.aplicar()
        #expect(almacen.fase == .aplicado)
        #expect(almacen.resultado?.verificacion?.ok == true)
        #expect(cambios == 1, "Inicio y Avisos vuelven a leer en cuanto se arregla")
        let firmaAplicar = try #require(firmador.snapshot().last)
        #expect(firmaAplicar.accion == "asistente.reparacion")
        #expect(firmaAplicar.huella == planDTO.huella)
        #expect(firmaAplicar.autorizada)

        let aplicarEntrada = try objeto(registro.snapshot().first {
            if case .asistenteAplicar(let id) = $0.orden { return id == planId }
            return false
        }?.stdin)
        #expect(aplicarEntrada["version_contrato"] as? Int == 1)
        let confirmacion = try #require(aplicarEntrada["confirmacion"] as? [String: Any])
        #expect(confirmacion["confirmado"] as? Bool == true)
        #expect(confirmacion["huella"] as? String == planDTO.huella)
        #expect(confirmacion["firma"] is [String: Any])
        #expect(aplicarEntrada["deshacer"] == nil)

        await almacen.deshacer()
        #expect(almacen.fase == .deshecho)
        #expect(cambios == 2)
        let firmaDeshacer = try #require(firmador.snapshot().last)
        #expect(firmaDeshacer.huella == aplicadoDTO.deshacer?.huella)
        let deshacerEntrada = try objeto(registro.snapshot().first {
            if case .asistenteAplicar(let id) = $0.orden { return id == aplicacionId }
            return false
        }?.stdin)
        #expect(deshacerEntrada["deshacer"] as? Bool == true)
        #expect(deshacerEntrada["version_contrato"] as? Int == 1)
    }

    @Test("Un fallo al aplicar deja el mensaje y no inventa un deshacer")
    func falloAplicar() async throws {
        let registro = RegistroReparacion()
        let firmador = FirmadorReparacionDoble()
        let diagnostico = try datos("diagnostico_permisos")
        let plan = try datos("plan_permisos")
        let fallo = try JSONSerialization.data(withJSONObject: [
            "version_contrato": 1,
            "estado": "error",
            "plan_id": "NSW8gKim3gPTRixqQER4jourFjWZP-BX",
            "error": ["codigo": "verificacion", "mensaje": "la reparación no se pudo comprobar"],
            "revertido": false,
            "reversion": ["aplicada": false, "detalle": "no hubo efecto previo"],
        ])
        let ejecutor = EjecutorReparacionDoble(registro: registro) { orden, _ in
            switch orden {
            case .asistenteDiagnosticar("permisos"):
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: diagnostico)
            case .asistentePlan("permisos:4eda1f037c4f6780"):
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: plan)
            case .asistenteAplicar:
                return RespuestaRunner(orden: orden, codigoSalida: 1, datos: fallo)
            default:
                throw DobleAlmacenError.sinRespuesta(orden)
            }
        }
        let almacen = AlmacenReparacionAsistente(
            cliente: BackendCliente(ejecutor: ejecutor), firmador: firmador)
        almacen.abrir(codigo: "permisos")
        await esperar { almacen.fase == .plan }
        await almacen.aplicar()
        if case let .error(mensaje) = almacen.fase {
            #expect(mensaje.contains("no se pudo comprobar"))
        } else {
            Issue.record("se esperaba fase de error, hay \(almacen.fase)")
        }
        #expect(almacen.resultado?.deshacer == nil)
        #expect(almacen.detalle == "no hubo efecto previo")
        #expect(!almacen.puedeDeshacer, "un fallo sin vuelta atrás no ofrece deshacer")
    }
}

// MARK: - Captura sin efectos, ids del backend y cierre durante la operación

/// Ejecutor que tarda en aplicar o deshacer: deja cerrar la hoja a mitad de la orden.
struct EjecutorReparacionLento: EjecutorBackend, Sendable {
    let respuesta: @Sendable (OrdenBackend, Data?) throws -> RespuestaRunner

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        if case .asistenteAplicar = orden {
            try? await Task.sleep(for: .milliseconds(250))
        }
        return try respuesta(orden, jsonStdin)
    }
}

@Suite("Captura, ids y cierre", .serialized, .estadoDePruebaPropio)
@MainActor
struct AsistenteReparacionRonda2Tests {
    private func fuenteApp(_ relativa: String) throws -> String {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: raiz.appendingPathComponent("Sources/GestorModelos/\(relativa)"),
                          encoding: .utf8)
    }

    private func fuenteCore(_ relativa: String) throws -> String {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: raiz.appendingPathComponent("Sources/GestorModelosCore/\(relativa)"),
                          encoding: .utf8)
    }

    private func datos(_ nombre: String) throws -> Data {
        try Fixture.datos(nombre)
    }

    private func planVariante(_ cambios: [String: Any]) throws -> RespuestaPlanReparacionAsistente {
        let objeto = try #require(
            try JSONSerialization.jsonObject(with: datos("plan_permisos")) as? [String: Any])
        var copia = objeto
        for (clave, valor) in cambios { copia[clave] = valor }
        let datos = try JSONSerialization.data(withJSONObject: copia)
        return try JSONDecoder().decode(RespuestaPlanReparacionAsistente.self, from: datos)
    }

    @Test("La captura de reparación solo admite escenarios de lectura")
    func escenariosSoloLectura() {
        #expect(ArgumentosCaptura.escenarioReparacion(
            en: ["--seccion=asistente", "--reparacion=plan"]) == .plan)
        #expect(ArgumentosCaptura.escenarioReparacion(
            en: ["--seccion=asistente", "--reparacion=seccion"]) == .seccion)
        #expect(ArgumentosCaptura.escenarioReparacion(
            en: ["--seccion=asistente", "--reparacion=deshacer"]) == nil)
        #expect(ArgumentosCaptura.escenarioReparacion(
            en: ["--seccion=asistente", "--reparacion=aplicado"]) == nil)
        #expect(ArgumentosCaptura.escenarioReparacion(
            en: ["--reparacion=plan"]) == nil, "sin --seccion no hay captura")
    }

    @Test("La ruta de captura no aplica ni deshace sin clic y exige una ranura")
    func capturaSinEfectos() throws {
        let fuente = try fuenteApp("AlmacenApp+Reparacion.swift")
        #expect(fuente.contains("ArgumentosCaptura.entornoDeRanura()"))
        #expect(!fuente.contains(".aplicar()"))
        #expect(!fuente.contains(".deshacer()"))
        #expect(!fuente.contains("\"aplicado\""))
        #expect(!fuente.contains("\"deshacer\""))
    }

    @Test("Solo la app de pruebas de una ranura interpreta los argumentos de captura")
    func entornoDeRanura() {
        #expect(ArgumentosCaptura.entornoDeRanura(bundle: "dev.swon.brida.pruebas"))
        #expect(ArgumentosCaptura.entornoDeRanura(bundle: "dev.swon.brida.pruebas.3"))
        #expect(!ArgumentosCaptura.entornoDeRanura(bundle: "dev.swon.brida"))
        #expect(!ArgumentosCaptura.entornoDeRanura(bundle: nil))
    }

    @Test("Los ids de servicio y descarga siguen la clave exacta del backend")
    func identificadoresDelBackend() {
        #expect(IdentificadorInstanciaAsistente.clave("") == "x")
        #expect(IdentificadorInstanciaAsistente.clave("  dos  espacios ") == "dos-espacios")
        #expect(IdentificadorInstanciaAsistente.clave("--borde--") == "borde")
        #expect(IdentificadorInstanciaAsistente.clave("a_b.c:d@e-f") == "a_b.c:d@e-f")
        #expect(IdentificadorInstanciaAsistente.clave("ñandú 3") == "and-3")
        #expect(IdentificadorInstanciaAsistente.clave(String(repeating: "a", count: 130)).count == 120)
        #expect(IdentificadorInstanciaAsistente.servicio(modelo: "qwen 3+") == "motor_caido:qwen-3")
        #expect(IdentificadorInstanciaAsistente.servicio(codigo: "motor_colgado", modelo: "qwen 3+")
                == "motor_colgado:qwen-3")
        #expect(IdentificadorInstanciaAsistente.descarga(id: "prueba_atascada")
                == "descarga_fallida:descarga-prueba_atascada")
        #expect(IdentificadorInstanciaAsistente.descarga(id: "a b")
                == "descarga_fallida:descarga-a-b")
        #expect(IdentificadorInstanciaAsistente.descarga(id: "")
                == "descarga_fallida:descarga")
    }

    @Test("Un plan no reversible o sin confirmación no se ofrece para aplicar")
    func planSoloReversibleYConfirmado() throws {
        #expect(try Fixture.decodificar(RespuestaPlanReparacionAsistente.self,
                                        "plan_permisos").esAplicable)
        #expect(!(try planVariante(["reversible": false]).esAplicable))
        #expect(!(try planVariante(["requiere_confirmacion": false]).esAplicable))
    }

    @Test("Cerrar la hoja no termina la app")
    func hojaNoTerminaLaApp() throws {
        let hoja = try fuenteApp("Reparacion/HojaReparacionAsistente.swift")
        #expect(!hoja.contains("NSApp.terminate"))
        #expect(!hoja.contains("exit("))
        #expect(hoja.contains("@Environment(\\.cerrarBrida)"), "Cerrar/Cancelar usan el dismiss de la hoja")
        let almacen = try fuenteApp("AlmacenReparacionAsistente.swift")
        #expect(!almacen.contains("NSApp.terminate"))
        #expect(!almacen.contains("exit("))
    }

    @Test("Las respuestas correctas llevan error nulo y las entradas, version_contrato")
    func contratoAppBackendCompleto() throws {
        for nombre in ["diagnostico_permisos", "plan_permisos",
                       "aplicado_permisos", "deshecho_permisos"] {
            let objeto = try #require(
                try JSONSerialization.jsonObject(with: datos(nombre)) as? [String: Any])
            #expect(objeto["error"] is NSNull, "\(nombre) debe traer error: null")
            #expect(objeto["version_contrato"] as? Int == 1, "\(nombre) debe declarar el contrato")
        }
        let firma = DatosFirmaBrida(fecha: "2026-12-01T05:00:00Z", nonce: "n",
                                    valor: Data(repeating: 1, count: 64).base64EncodedString())
        for entrada in [try EntradaAplicarReparacionAsistente(huella: "sha256:x", firma: firma).datosJSON(),
                        try EntradaDeshacerReparacionAsistente(huella: "sha256:x", firma: firma).datosJSON()] {
            let objeto = try #require(try JSONSerialization.jsonObject(with: entrada) as? [String: Any])
            #expect(objeto["version_contrato"] as? Int == 1)
        }
        let cliente = try fuenteCore("Runner/BackendCliente+AsistenteReparacion.swift")
        #expect(cliente.contains("{\\\"version_contrato\\\":1}"),
                "plan-reparacion envía version_contrato aunque el backend vuelva a diagnosticar")
    }

    @Test("Si la instancia pedida no aparece, no se prepara otro servicio")
    func instanciaPedidaAusente() async throws {
        let registro = RegistroReparacion()
        let firmador = FirmadorReparacionDoble()
        let diagnostico = try datos("diagnostico_permisos")
        let ejecutor = EjecutorReparacionDoble(registro: registro) { orden, _ in
            switch orden {
            case .asistenteDiagnosticar("permisos"):
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: diagnostico)
            default:
                throw DobleAlmacenError.sinRespuesta(orden)
            }
        }
        let almacen = AlmacenReparacionAsistente(
            cliente: BackendCliente(ejecutor: ejecutor), firmador: firmador)
        almacen.abrir(codigo: "permisos", instancia: "permisos:otra-instancia")
        _ = await esperarConPlazo(cada: .milliseconds(10)) { almacen.fase != .diagnosticando }
        #expect(almacen.fase == .eligiendo)
        #expect(almacen.plan == nil)
        #expect(registro.snapshot().allSatisfy {
            if case .asistentePlan = $0.orden { return false }
            return true
        })
    }

    @Test("Cerrar durante «Aplicando» no cierra la hoja y conserva el resultado")
    func cierreBloqueadoDuranteAplicar() async throws {
        let almacen = try almacenLento()
        almacen.abrir(codigo: "permisos")
        await esperarFase(almacen, .plan)
        let tarea = Task { await almacen.aplicar() }
        await esperarFase(almacen, .aplicando)
        #expect(almacen.abierta)
        almacen.solicitarCierre()
        #expect(almacen.abierta, "la hoja no se cierra mientras el backend aplica")
        await tarea.value
        #expect(almacen.fase == .aplicado)
        #expect(almacen.abierta)
        #expect(almacen.resumenReparacionReciente?.hasPrefix("Reparado y comprobado") == true)
    }

    @Test("Un cierre forzado durante la aplicación no pierde el resultado ni la vuelta atrás")
    func cierreForzadoConservaAplicar() async throws {
        let almacen = try almacenLento()
        almacen.abrir(codigo: "permisos")
        await esperarFase(almacen, .plan)
        let tarea = Task { await almacen.aplicar() }
        await esperarFase(almacen, .aplicando)
        almacen.cerrar()
        #expect(!almacen.abierta)
        await tarea.value
        #expect(almacen.fase == .aplicado)
        #expect(almacen.resultado?.verificacion?.ok == true)
        #expect(almacen.resumenReparacionReciente?.hasPrefix("Reparado y comprobado") == true)
        #expect(almacen.puedeDeshacer, "con la hoja cerrada, el Asistente ofrece deshacer lo aplicado")
        await almacen.deshacer()
        #expect(almacen.fase == .deshecho)
        #expect(almacen.resumenReparacionReciente?.hasPrefix("Deshecho y comprobado") == true)
    }

    @Test("Un cierre forzado durante el deshacer conserva el resultado")
    func cierreForzadoConservaDeshacer() async throws {
        let almacen = try almacenLento()
        almacen.abrir(codigo: "permisos")
        await esperarFase(almacen, .plan)
        await almacen.aplicar()
        #expect(almacen.fase == .aplicado)
        let tarea = Task { await almacen.deshacer() }
        await esperarFase(almacen, .deshaciendo)
        almacen.cerrar()
        await tarea.value
        #expect(almacen.fase == .deshecho)
        #expect(almacen.resumenReparacionReciente?.hasPrefix("Deshecho y comprobado") == true)
    }

    @Test("Sin hallazgos de descarga, la hoja explica la ventana de 24 horas")
    func pistaSinHallazgosExplicaLaVentanaDe24Horas() async throws {
        var catalogo = try #require(
            try JSONSerialization.jsonObject(with: datos("diagnostico_permisos")) as? [String: Any])
        catalogo["diagnosticos"] = []
        let vacio = try JSONSerialization.data(withJSONObject: catalogo)
        let diagnostico = try datos("diagnostico_permisos")
        let plan = try datos("plan_permisos")
        let ejecutor = EjecutorReparacionDoble(registro: RegistroReparacion()) { orden, _ in
            switch orden {
            case .asistenteDiagnosticar("descarga_fallida"):
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: vacio)
            case .asistenteDiagnosticar("permisos"):
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: diagnostico)
            case .asistentePlan("permisos:4eda1f037c4f6780"):
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: plan)
            default:
                throw DobleAlmacenError.sinRespuesta(orden)
            }
        }
        let almacen = AlmacenReparacionAsistente(
            cliente: BackendCliente(ejecutor: ejecutor), firmador: FirmadorReparacionDoble())
        almacen.abrir(codigo: "descarga_fallida")
        _ = await esperarConPlazo(cada: .milliseconds(10)) { almacen.fase != .diagnosticando }
        #expect(almacen.fase == .sinHallazgos)
        #expect(almacen.pistaSinHallazgos
                == "El Asistente solo ve fallos de descarga de las últimas 24 horas.")
        almacen.abrir(codigo: "permisos")
        await esperarFase(almacen, .plan)
        #expect(almacen.fase == .plan)
        #expect(almacen.pistaSinHallazgos == nil, "la pista es solo para descargas fallidas")
    }

    @Test("Tras cerrar la hoja, el Asistente deshace con la firma y la huella del backend")
    func deshacerTrasCerrarLaHoja() async throws {
        let registro = RegistroReparacion()
        let firmador = FirmadorReparacionDoble()
        let plan = try datos("plan_permisos")
        let aplicado = try datos("aplicado_permisos")
        let deshecho = try datos("deshecho_permisos")
        let diagnostico = try datos("diagnostico_permisos")
        let planDTO = try JSONDecoder().decode(RespuestaPlanReparacionAsistente.self, from: plan)
        let aplicadoDTO = try JSONDecoder().decode(RespuestaAplicarReparacionAsistente.self, from: aplicado)
        let planId = try #require(planDTO.planId)
        let aplicacionId = try #require(aplicadoDTO.aplicacionId)
        let ejecutor = EjecutorReparacionDoble(registro: registro) { orden, _ in
            switch orden {
            case .asistenteDiagnosticar("permisos"):
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: diagnostico)
            case .asistentePlan("permisos:4eda1f037c4f6780"):
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: plan)
            case .asistenteAplicar(let id) where id == planId:
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: aplicado)
            case .asistenteAplicar(let id) where id == aplicacionId:
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: deshecho)
            default:
                throw DobleAlmacenError.sinRespuesta(orden)
            }
        }
        let almacen = AlmacenReparacionAsistente(
            cliente: BackendCliente(ejecutor: ejecutor), firmador: firmador)
        almacen.abrir(codigo: "permisos")
        await esperarFase(almacen, .plan)
        #expect(!almacen.puedeDeshacer, "sin reparación aplicada no hay nada que deshacer")
        await almacen.aplicar()
        #expect(almacen.puedeDeshacer)

        // La persona cierra la hoja: el resultado sigue en el Asistente y el deshacer también.
        almacen.cerrar()
        #expect(!almacen.abierta)
        #expect(almacen.resultado == nil)
        #expect(almacen.puedeDeshacer, "el deshacer sobrevive al cierre de la hoja")
        await almacen.deshacer()

        #expect(almacen.fase == .deshecho)
        let firma = try #require(firmador.snapshot().last)
        #expect(firma.accion == "asistente.reparacion")
        #expect(firma.huella == aplicadoDTO.deshacer?.huella)
        #expect(firma.autorizada, "el deshacer del Asistente exige el mismo clic firmado")
        let entrada = try objeto(registro.snapshot().first {
            if case .asistenteAplicar(let id) = $0.orden { return id == aplicacionId }
            return false
        }?.stdin)
        #expect(entrada["deshacer"] as? Bool == true)
        #expect(entrada["version_contrato"] as? Int == 1)
        let resumen = try #require(almacen.resumenReparacionReciente)
        #expect(resumen.hasPrefix("Deshecho y comprobado"))
        #expect(resumen.contains("Permisos del estado"), "conserva el nombre del fallo reparado")
        #expect(!almacen.puedeDeshacer)
    }

    private func objeto(_ datos: Data?) throws -> [String: Any] {
        let datos = try #require(datos)
        return try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
    }

    private func esperarFase(_ almacen: AlmacenReparacionAsistente,
                             _ fase: AlmacenReparacionAsistente.Fase) async {
        for _ in 0..<300 {
            if almacen.fase == fase { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private func almacenLento() throws -> AlmacenReparacionAsistente {
        let registro = RegistroReparacion()
        let firmador = FirmadorReparacionDoble()
        let diagnostico = try datos("diagnostico_permisos")
        let plan = try datos("plan_permisos")
        let aplicado = try datos("aplicado_permisos")
        let datosDeshecho = try datos("deshecho_permisos")
        let planDTO = try JSONDecoder().decode(RespuestaPlanReparacionAsistente.self, from: plan)
        let aplicadoDTO = try JSONDecoder().decode(RespuestaAplicarReparacionAsistente.self, from: aplicado)
        let planId = try #require(planDTO.planId)
        let aplicacionId = try #require(aplicadoDTO.aplicacionId)
        let ejecutor = EjecutorReparacionLento { orden, _ in
            switch orden {
            case .asistenteDiagnosticar("permisos"):
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: diagnostico)
            case .asistentePlan("permisos:4eda1f037c4f6780"):
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: plan)
            case .asistenteAplicar(let id) where id == planId:
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: aplicado)
            case .asistenteAplicar(let id) where id == aplicacionId:
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datosDeshecho)
            default:
                throw DobleAlmacenError.sinRespuesta(orden)
            }
        }
        return AlmacenReparacionAsistente(
            cliente: BackendCliente(ejecutor: ejecutor), firmador: firmador)
    }
}
