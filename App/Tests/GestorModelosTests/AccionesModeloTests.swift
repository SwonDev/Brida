//
//  AccionesModeloTests.swift — acciones sobre un modelo con dobles del ejecutor
//
//  Nunca se invocan las órdenes reales de ajuste, carga ni descarga. Se
//  comprueba la huella de confirmación y que no se afirma éxito sin efecto
//  observado en la relectura de `estado-app`.
//

import Foundation
@testable import GestorModelos
import GestorModelosCore
import Testing

actor RegistroOrdenesAccion {
    private(set) var ordenes: [OrdenBackend] = []
    private(set) var stdins: [Data?] = []

    func registrar(_ orden: OrdenBackend, _ datos: Data?) {
        ordenes.append(orden)
        stdins.append(datos)
    }

    func instantanea() -> ([OrdenBackend], [Data?]) { (ordenes, stdins) }
}

struct EjecutorAcciones: EjecutorBackend, Sendable {
    let registro: RegistroOrdenesAccion
    let responder: @Sendable (OrdenBackend) -> Result<RespuestaRunner, RunnerError>

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        await registro.registrar(orden, jsonStdin)
        return try responder(orden).get()
    }
}

nonisolated func modeloPrueba(
    id: String = "qwen3.5-0.8b", activo: Bool? = nil, contexto: Int? = nil,
    razonamiento: String? = nil, motor: String? = nil, motorElegido: String? = nil
) throws -> ModeloSnapshot {
    var objeto = try Fixture.objeto("estado_app_exito")
    guard var modelos = objeto["modelos"] as? [[String: Any]] else {
        throw FixtureError.faltaFixture("modelos")
    }
    guard let i = modelos.firstIndex(where: { ($0["id"] as? String) == id }) else {
        throw FixtureError.faltaFixture(id)
    }
    if let activo { modelos[i]["activo"] = activo }
    if let contexto { modelos[i]["contexto"] = contexto }
    if let razonamiento { modelos[i]["razonamiento"] = razonamiento }
    if let motor { modelos[i]["motor"] = motor }
    if let motorElegido { modelos[i]["motor_elegido"] = motorElegido }
    objeto["modelos"] = modelos
    let estado = try JSONDecoder().decode(RespuestaEstadoApp.self, from: Fixture.datos(objeto))
    return estado.modelos[i]
}

@Suite("Acciones de modelo con dobles", .serialized, .estadoDePruebaPropio)
struct AccionesModeloTests {
    private func firmaPrueba() -> DatosFirmaBrida {
        DatosFirmaBrida(fecha: "2026-11-25T00:00:00Z", nonce: "nonce-prueba-0001", valor: "firma-prueba")
    }

    private func servicio(
        registro: RegistroOrdenesAccion,
        responder: @escaping @Sendable (OrdenBackend) -> Result<RespuestaRunner, RunnerError>
    ) -> AccionesModeloServicio {
        AccionesModeloServicio(cliente: BackendCliente(
            ejecutor: EjecutorAcciones(registro: registro, responder: responder)))
    }

    @Test("Preparar contexto no aplica: solo devuelve la huella y persiste")
    func prepararNoAplica() async throws {
        let registro = RegistroOrdenesAccion()
        let servicio = servicio(registro: registro) { respuestaFixture($0, "ajuste_preparado") }
        let modelo = try modeloPrueba()
        let solicitud = try await servicio.preparar(.contexto(8192), modelo: modelo)
        #expect(solicitud.persistente)
        #expect(solicitud.huella == "huella-t18-contexto-8192")
        let (ordenes, _) = await registro.instantanea()
        #expect(ordenes == [.ajuste(.contexto(ident: modelo.idBackend, tokens: 8192))])
    }

    @Test("Confirmar envía la huella y solo afirma éxito tras releer el cambio")
    func confirmarConEfecto() async throws {
        let registro = RegistroOrdenesAccion()
        let servicio = servicio(registro: registro) { respuestaFixture($0, "ajuste_aplicado") }
        let modelo = try modeloPrueba()
        let solicitud = try await servicio.preparar(.contexto(8192), modelo: modelo)
        let resultado = await servicio.confirmar(solicitud, firma: firmaPrueba()) {
            try? modeloPrueba(contexto: 8192)
        }
        #expect(resultado.estado == .aplicado)
        #expect(resultado.propagacion == "desconocido")
        let (ordenes, stdins) = await registro.instantanea()
        #expect(ordenes.last == .ajusteConfirmar(.contexto(ident: modelo.idBackend, tokens: 8192)))
        let cuerpo = try #require(stdins.last ?? nil)
        let json = try #require(try JSONSerialization.jsonObject(with: cuerpo) as? [String: Any])
        #expect(json["version_contrato"] as? Int == 1)
        let confirmacion = try #require(json["confirmacion"] as? [String: Any])
        #expect(confirmacion["confirmado"] as? Bool == true)
        #expect(confirmacion["huella"] as? String == "huella-t18-contexto-8192")
        let firma = try #require(confirmacion["firma"] as? [String: Any])
        #expect(firma["algoritmo"] as? String == "ecdsa-p256-sha256")
        #expect(firma["nonce"] as? String == "nonce-prueba-0001")
        #expect(firma["valor"] as? String == "firma-prueba")
    }

    @Test("Sin efecto en la relectura no hay éxito, aunque la orden dijera aplicado")
    func sinEfectoNoEsExito() async throws {
        let registro = RegistroOrdenesAccion()
        let servicio = servicio(registro: registro) { respuestaFixture($0, "ajuste_aplicado") }
        let solicitud = try await servicio.preparar(.contexto(8192), modelo: try modeloPrueba())
        let resultado = await servicio.confirmar(solicitud, firma: firmaPrueba()) { try? modeloPrueba() }
        #expect(resultado.estado == .sinEfecto)
        #expect(resultado.detalle.contains("relectura"))
    }

    @Test("Un ajuste persistente sin firma no llega al verbo de confirmación")
    func ajusteSinFirmaNoMuta() async throws {
        let registro = RegistroOrdenesAccion()
        let servicio = servicio(registro: registro) { respuestaFixture($0, "ajuste_preparado") }
        let solicitud = try await servicio.preparar(.contexto(8192), modelo: try modeloPrueba())

        let resultado = await servicio.confirmar(solicitud, firma: nil) { nil }
        let (ordenes, stdins) = await registro.instantanea()
        #expect(resultado.estado == .fallo)
        #expect(ordenes == [.ajuste(.contexto(ident: solicitud.modeloId, tokens: 8192))])
        #expect(stdins == [nil])
    }

    @Test("Motor: solo se ofrecen los del modelo y no se toca motor_elegido")
    func motorDelModelo() async throws {
        let registro = RegistroOrdenesAccion()
        let servicio = servicio(registro: registro) { respuestaFixture($0, "ajuste_preparado") }
        let modelo = try modeloPrueba(id: "inkling-2-mini", motorElegido: "mtplx")
        let solicitud = try await servicio.preparar(.motor("omlx"), modelo: modelo)
        #expect(modelo.motorElegido == "mtplx")
        #expect(solicitud.persistente)
        let (ordenes, _) = await registro.instantanea()
        #expect(ordenes == [.ajuste(.motor(ident: "inkling-2-mini", motor: "omlx"))])
        #expect(ordenes != [.ajuste(.motor(ident: "inkling-2-mini", motor: "mtplx"))])
    }

    @Test("Cargar sin firma no llega a mutar nada")
    func cargaSinFirmaNoMuta() async throws {
        let registro = RegistroOrdenesAccion()
        let servicio = servicio(registro: registro) { orden in
            orden.usaStdinJSON
                ? respuestaFixture(orden, "modelo-trabajo-aceptado")
                : respuestaFixture(orden, "modelo-preparar-cargar")
        }
        let solicitud = try await servicio.preparar(.cargar, modelo: try modeloPrueba())
        #expect(solicitud.huella?.isEmpty == false)
        let resultado = await servicio.confirmar(solicitud, firma: nil) { try? modeloPrueba(activo: true) }
        #expect(resultado.estado == .fallo)
        #expect(resultado.detalle.contains("firma"))
        let (ordenes, _) = await registro.instantanea()
        #expect(ordenes == [.modeloCargar(solicitud.modeloId)])
    }

    @Test("Cargar confirmado lanza el trabajo del modelo con huella y firma")
    func cargaConfirmadaLanzaTrabajo() async throws {
        let registro = RegistroOrdenesAccion()
        let servicio = servicio(registro: registro) { orden in
            orden.usaStdinJSON
                ? respuestaFixture(orden, "modelo-trabajo-aceptado")
                : respuestaFixture(orden, "modelo-preparar-cargar")
        }
        let modelo = try modeloPrueba()
        let solicitud = try await servicio.preparar(.cargar, modelo: modelo)
        #expect(solicitud.efectos.contains { $0.contains("32768") })
        let resultado = await servicio.confirmar(solicitud, firma: firmaPrueba()) { try? modeloPrueba(activo: true) }
        #expect(resultado.estado == .enCurso)
        #expect(resultado.jobId == "c41f9580")
        let (ordenes, stdins) = await registro.instantanea()
        #expect(ordenes.last == .modeloCargarConfirmar(modelo.idBackend))
        let cuerpo = try #require(stdins.last ?? nil)
        let json = try #require(try JSONSerialization.jsonObject(with: cuerpo) as? [String: Any])
        #expect(json["version_contrato"] as? Int == 1)
        let confirmacion = try #require(json["confirmacion"] as? [String: Any])
        #expect(confirmacion["confirmado"] as? Bool == true)
        #expect(confirmacion["huella"] as? String == solicitud.huella)
        #expect((confirmacion["firma"] as? [String: Any])?["nonce"] as? String == "nonce-prueba-0001")
    }

    @Test("Parar un modelo es del modelo pedido y el trabajo comprobado da éxito")
    func pararModeloYResultado() async throws {
        let registro = RegistroOrdenesAccion()
        let servicio = servicio(registro: registro) { orden in
            orden.usaStdinJSON
                ? respuestaFixture(orden, "modelo-trabajo-completado")
                : respuestaFixture(orden, "modelo-preparar-liberar")
        }
        let modelo = try modeloPrueba(id: "qwen3.5-0.8b", activo: true)
        let solicitud = try await servicio.preparar(.liberar, modelo: modelo)
        let enCurso = await servicio.confirmar(solicitud, firma: firmaPrueba()) { try? modeloPrueba(activo: false) }
        #expect(enCurso.estado == .enCurso)
        let (ordenes, _) = await registro.instantanea()
        #expect(ordenes.last == .modeloLiberarConfirmar("qwen3.5-0.8b"))
        let trabajo = try JSONDecoder().decode(
            RespuestaTrabajo.self, from: try Fixture.datos("modelo-trabajo-completado-liberar"))
        let final = try #require(servicio.resultado(
            deTrabajo: trabajo, operacion: .liberar, modeloId: "qwen3.5-0.8b"))
        #expect(final.estado == .aplicado)
        #expect(final.propagacion == "no remota")
        #expect(final.efectos.contains { $0.contains("parado") })
    }

    @Test("Un trabajo fallido explica el motivo y nunca se presenta como aplicado")
    func trabajoFallidoExplica() async throws {
        let registro = RegistroOrdenesAccion()
        let servicio = servicio(registro: registro) { orden in
            orden.usaStdinJSON
                ? respuestaFixture(orden, "modelo-trabajo-fallido")
                : respuestaFixture(orden, "modelo-preparar-cargar")
        }
        let solicitud = try await servicio.preparar(.cargar, modelo: try modeloPrueba())
        let salida = await servicio.confirmar(solicitud, firma: firmaPrueba()) { nil }
        #expect(salida.estado == .fallo)
        #expect(salida.detalle.contains("No cabe"))
        let trabajo = try JSONDecoder().decode(
            RespuestaTrabajo.self, from: try Fixture.datos("modelo-trabajo-fallido"))
        let final = try #require(servicio.resultado(deTrabajo: trabajo, operacion: .cargar, modeloId: "x"))
        #expect(final.estado == .fallo)
        #expect(final.detalle.contains("No cabe"))
    }

    @Test("Una carga que acabó con otro motor dice cuál usó y por qué", arguments: [OperacionModelo.cargar, .reiniciar])
    func cargaConOtroMotor(operacion: OperacionModelo) async throws {
        let servicio = servicio(registro: RegistroOrdenesAccion()) { _ in .failure(RunnerError.ordenDesconocida) }
        let trabajo = try JSONDecoder().decode(
            RespuestaTrabajo.self, from: try Fixture.datos("modelo-trabajo-otro-motor"))
        let final = try #require(servicio.resultado(deTrabajo: trabajo, operacion: operacion, modeloId: "x"))
        #expect(final.estado == .aplicado)
        #expect(final.detalle.hasSuffix(" Usé llama.cpp a 32K porque el motor elegido no cabía en memoria; "
            + "este motor necesita unos 1,9 GB y el límite de memoria es 64 GB."))
        let normal = try JSONDecoder().decode(
            RespuestaTrabajo.self, from: try Fixture.datos("modelo-trabajo-completado"))
        #expect(servicio.resultado(deTrabajo: normal, operacion: .cargar, modeloId: "x")?.detalle
            == "Modelo cargado y respondiendo.")
    }

    @Test("Un fallo a mitad de la descarga automática muestra lo ya descargado junto al motivo")
    func falloAMitadDeLaDescargaMuestraEfectos() async throws {
        let registro = RegistroOrdenesAccion()
        let servicio = servicio(registro: registro) { _ in .failure(RunnerError.ordenDesconocida) }
        // Fixture del fallo real con los efectos ya producidos por la descarga automática.
        var objeto = try Fixture.objeto("modelo-trabajo-fallido")
        objeto["efectos"] = ["«ocioso-1» parado"]
        let trabajo = try JSONDecoder().decode(RespuestaTrabajo.self, from: try Fixture.datos(objeto))
        let final = try #require(servicio.resultado(deTrabajo: trabajo, operacion: .cargar, modeloId: "x"))
        #expect(final.estado == .fallo)
        #expect(final.efectos == ["«ocioso-1» parado"])
        #expect(final.detalle.contains("No cabe"))
    }

    @Test("Preparar una carga imposible devuelve el motivo del backend, no un código de salida")
    func prepararImposibleExplica() async throws {
        let registro = RegistroOrdenesAccion()
        let servicio = servicio(registro: registro) { respuestaFixture($0, "modelo-preparar-no-cabe") }
        do {
            _ = try await servicio.preparar(.cargar, modelo: try modeloPrueba(id: "hy4-flash"))
            Issue.record("la preparación debía fallar")
        } catch let error as ErrorBackend {
            guard case let .fallo(codigo, mensaje) = error else {
                Issue.record("error inesperado: \(error)")
                return
            }
            #expect(codigo == "memoria")
            #expect(mensaje.contains("No cabe"))
        }
    }

    @Test("Probar crea un trabajo consultable sin afirmar finalización")
    func probarJob() async throws {
        let registro = RegistroOrdenesAccion()
        let servicio = servicio(registro: registro) { respuestaFixture($0, "trabajo_iniciado") }
        let solicitud = try await servicio.preparar(.probar, modelo: try modeloPrueba())
        let resultado = await servicio.confirmar(solicitud, firma: nil) { try? modeloPrueba() }
        #expect(resultado.estado == .enCurso)
        #expect(resultado.jobId == "verif-t18-01")
        let (ordenes, _) = await registro.instantanea()
        #expect(ordenes.contains(.trabajoIniciar))
    }

    @Test("Cargar y Probar tienen etiquetas propias, no el rótulo del grupo")
    func etiquetasAccesiblesPropias() {
        let nombre = "Inkling 2 Mini Afinado"
        let etiquetas = [
            EtiquetasAccionesModelo.cargar(nombre),
            EtiquetasAccionesModelo.liberar(nombre),
            EtiquetasAccionesModelo.reiniciar(nombre),
            EtiquetasAccionesModelo.probar(nombre),
        ]
        // El defecto era heredar «Acciones del modelo …»: VoiceOver anunciaba
        // lo mismo en Cargar y en Probar.
        #expect(Set(etiquetas).count == etiquetas.count)
        #expect(etiquetas.allSatisfy { $0.contains(nombre) })
        #expect(!etiquetas.contains("Acciones del modelo \(nombre)"))
    }
}
