//
//  AutoaprovisionEmisorTests.swift — emisor de la revisión automática
//
//  Ejecutor doble que registra las órdenes y puede retenerlas: cuenta envíos, comprueba que el hilo
//  principal sigue libre con el backend lento y que solo se espera mientras hay una pasada. La última
//  prueba usa el runner real contra el CLI de otra copia cuando se le da su carpeta.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

private actor EjecutorRevision: EjecutorBackend {
    private(set) var ordenes: [OrdenBackend] = []
    private var respuestas: [String]
    private let modeloTrabajando: Bool
    private let fallo: RunnerError?
    private var retener: Bool
    private var retenerEsperas: Bool
    private var retenidas: [CheckedContinuation<Void, Never>] = []

    init(_ respuestas: [String] = [], modeloTrabajando: Bool = false, fallo: RunnerError? = nil,
         retener: Bool = false, retenerEsperas: Bool = false) {
        self.respuestas = respuestas
        self.modeloTrabajando = modeloTrabajando
        self.fallo = fallo
        self.retener = retener
        self.retenerEsperas = retenerEsperas
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        ordenes.append(orden)
        if let fallo { throw fallo }
        if orden == .estadoApp {
            var estado = try Fixture.objeto("estado_app_exito")
            if modeloTrabajando, var modelos = estado["modelos"] as? [[String: Any]] {
                modelos[0]["trabajando"] = true
                estado["modelos"] = modelos
            }
            return RespuestaRunner(orden: orden, codigoSalida: 0,
                                   datos: try JSONSerialization.data(withJSONObject: estado))
        }
        var esEspera = false
        if case .autoaprovisionObservar = orden { esEspera = true }
        if retener || (retenerEsperas && esEspera) { await withCheckedContinuation { retenidas.append($0) } }
        let json = respuestas.isEmpty ? vista("duplicado") : respuestas.removeFirst()
        return RespuestaRunner(orden: orden, codigoSalida: json.contains("\"codigo\"") ? 1 : 0,
                               datos: Data(json.utf8))
    }

    func soltar() {
        retener = false
        retenerEsperas = false
        retenidas.forEach { $0.resume() }
        retenidas = []
    }

    var enviadas: [OrdenBackend] { ordenes.filter { $0 != .estadoApp } }
}

private nonisolated func vista(_ estado: String, enCurso: Bool = false, cursor: Int = 1, ultima: String = "null") -> String {
    """
    {"version_contrato":1,"error":null,"estado":"\(estado)","cursor":\(cursor),"en_curso":\(enCurso),
     "pendiente":false,"ultima":\(ultima)}
    """
}

private nonisolated func pasada(aplicado: Bool = false, error: String = "null", aplicados: Int = 0, pendientes: Int = 0,
                    fallidos: Int = 0, omitidos: Int = 0, manuales: Int = 0, sinMotor: Int = 0) -> String {
    """
    {"estado":"ok","aplicado":\(aplicado),"error":\(error),"resumen":{"aplicados":\(aplicados),
     "pendientes":\(pendientes),"fallidos":\(fallidos),"aplazados":0,"omitidos":\(omitidos),
     "version_resumen":2,"actualizacion_manual":\(manuales),"sin_motor_de_crear":\(sinMotor)}}
    """
}

@MainActor
private func almacen(_ ejecutor: EjecutorRevision) -> AlmacenAutoaprovision {
    AlmacenAutoaprovision(cliente: BackendCliente(ejecutor: ejecutor))
}

private nonisolated func disparo(_ motivo: MotivoAutoaprovision, _ ventana: String, ocioso: Bool = true) -> OrdenBackend {
    .autoaprovisionDisparar(motivo: motivo, ventana: ventana, ocioso: ocioso)
}

@Suite(.estadoDePruebaPropio)
@MainActor
struct AutoaprovisionEmisorTests {
    @Test func unBackendLentoNoBloqueaElHiloPrincipal() async throws {
        let ejecutor = EjecutorRevision(retener: true)
        let emisor = almacen(ejecutor)
        let tarea = try #require(emisor.emitir(.abrirEstudio, ventana: "v1", trabajoPropio: false))
        // Con la orden aún sin respuesta, otro trabajo del MainActor arranca y termina.
        while await ejecutor.enviadas.isEmpty { await Task.yield() }
        let navegacion = Task { @MainActor in "navegable" }
        #expect(await navegacion.value == "navegable")
        #expect(emisor.fase == .sinDato)
        await ejecutor.soltar()
        await tarea.value
        #expect(emisor.fase == .sinDato)
    }

    @Test func dosVentanasEnvianDosEventosYElBackendDecide() async {
        let ejecutor = EjecutorRevision([vista("duplicado"), vista("duplicado")])
        let emisor = almacen(ejecutor)
        await emisor.emitir(.abrirEstudio, ventana: "v1", trabajoPropio: false)?.value
        await emisor.emitir(.pestana, ventana: "v2", trabajoPropio: false)?.value
        #expect(await ejecutor.enviadas == [disparo(.abrirEstudio, "v1"), disparo(.pestana, "v2")])
    }

    @Test(arguments: [(true, false), (false, true)])
    func conTrabajoEnCursoSeEnviaNoOcioso(propio: Bool, modelo: Bool) async {
        let ejecutor = EjecutorRevision([vista("aplazado")], modeloTrabajando: modelo)
        let emisor = almacen(ejecutor)
        await emisor.emitir(.ocio, ventana: "app", trabajoPropio: propio)?.value
        #expect(await ejecutor.enviadas == [disparo(.ocio, "app", ocioso: false)])
        #expect(emisor.fase == .aplazada)
        #expect(emisor.lectura == "Revisión aplazada por actividad")
    }

    @Test func unaPasadaEnCursoSeObservaUnaSolaVezHastaQueTermina() async {
        let ejecutor = EjecutorRevision([
            vista("en_marcha", enCurso: true, cursor: 3),
            vista("ok", enCurso: true, cursor: 4),
            vista("ok", cursor: 6, ultima: pasada(pendientes: 2)),
        ])
        let emisor = almacen(ejecutor)
        await emisor.emitir(.abrirEstudio, ventana: "v1", trabajoPropio: false)?.value
        #expect(emisor.fase == .revisando)
        await emisor.observador?.value
        #expect(await ejecutor.enviadas == [disparo(.abrirEstudio, "v1"),
                                            .autoaprovisionObservar(desde: 3), .autoaprovisionObservar(desde: 4)])
        #expect(emisor.lectura == "2 actualizaciones preparadas")
        // Sin pasada en curso no queda observador ni sondeo.
        #expect(emisor.observador == nil)
    }

    @Test func unEventoDuranteLaPasadaNoAbreUnSegundoObservador() async {
        // La espera queda sin respuesta, como con una pasada larga; el segundo evento la encuentra en curso.
        let ejecutor = EjecutorRevision([
            vista("en_marcha", enCurso: true, cursor: 3), vista("ocupado", enCurso: true, cursor: 4),
        ], retenerEsperas: true)
        let emisor = almacen(ejecutor)
        await emisor.emitir(.abrirEstudio, ventana: "v1", trabajoPropio: false)?.value
        while await ejecutor.enviadas.count < 2 { await Task.yield() }
        await emisor.emitir(.pestana, ventana: "v1", trabajoPropio: false)?.value
        for _ in 0..<100 { await Task.yield() }
        #expect(await ejecutor.enviadas == [disparo(.abrirEstudio, "v1"), .autoaprovisionObservar(desde: 3),
                                            disparo(.pestana, "v1")])
        #expect(emisor.fase == .revisando)
        await ejecutor.soltar()
        await emisor.observador?.value
    }

    @Test func sinBackendLaFaseEsErrorYElModoSeguroCalla() async {
        for (fallo, fase) in [(RunnerError.procesoNoDisponible, AlmacenAutoaprovision.Fase.error),
                              (.tiempoAgotado, .error), (.modoSeguro, .sinDato)] {
            let emisor = almacen(EjecutorRevision(fallo: fallo))
            await emisor.emitir(.abrirEstudio, ventana: "v1", trabajoPropio: false)?.value
            #expect(emisor.fase == fase)
        }
    }

    @Test func elSobreDeErrorConSalidaUnoConservaSuMotivo() async {
        let sobre = """
        {"version_contrato":1,"estado":"error","error":{"codigo":"journal","mensaje":"falta el registro"}}
        """
        await #expect(throws: ErrorBackend.fallo(codigo: "journal", mensaje: "falta el registro")) {
            try await BackendCliente(ejecutor: EjecutorRevision([sobre]))
                .dispararAutoaprovision(.abrirEstudio, ventana: "v1", ocioso: true)
        }
        let emisor = almacen(EjecutorRevision([sobre]))
        await emisor.emitir(.abrirEstudio, ventana: "v1", trabajoPropio: false)?.value
        #expect(emisor.lectura == nil)
    }

    @Test func laLecturaDistingueCadaResultado() async {
        let casos: [(String, String?, String?)] = [
            (pasada(), "Todo al día", nil),
            (pasada(pendientes: 1), "1 actualización preparada", nil),
            (pasada(omitidos: 1), "1 actualización preparada", nil),
            (pasada(manuales: 1), "1 actualización manual", "1 actualización manual"),
            (pasada(manuales: 2), "2 actualizaciones manuales", "2 actualizaciones manuales"),
            (pasada(pendientes: 2, manuales: 1), "2 actualizaciones preparadas · 1 actualización manual",
             "1 actualización manual"),
            (pasada(aplicado: true, aplicados: 2), "2 actualizaciones aplicadas", nil),
            // Un motor que no se pudo actualizar y no impide crear se cuenta en Motores, no aquí.
            (pasada(aplicados: 1, fallidos: 1), nil, nil),
            (pasada(fallidos: 1, manuales: 1), "1 actualización manual", "1 actualización manual"),
            (pasada(error: "\"reconciliacion\""), nil, nil),
            (pasada(fallidos: 1, sinMotor: 1), "Falta un motor para crear: instálalo en Motores", nil),
            (pasada(sinMotor: 2), "Faltan 2 motores para crear: instálalos en Motores", nil),
        ]
        for (ultima, texto, compacta) in casos {
            let emisor = almacen(EjecutorRevision([vista("duplicado", ultima: ultima)]))
            await emisor.emitir(.abrirEstudio, ventana: "v1", trabajoPropio: false)?.value
            #expect(emisor.lectura == texto)
            #expect(emisor.lecturaCompacta == compacta)
            let manual = compacta != nil
            #expect(emisor.iconoLectura == (manual ? .actualizacionManual : nil))
        }
        #expect(AlmacenAutoaprovision(fase: .sinDato).lectura == nil)
        #expect(AlmacenAutoaprovision(fase: .revisando).lectura == "Revisando actualizaciones…")
    }

    @Test func elEmisorCompartidoNoEmiteDesdeLasPruebas() {
        #expect(AlmacenAutoaprovision.compartido.emitir(.abrirEstudio, ventana: "v1", trabajoPropio: false) == nil)
    }

    @Test func lasFormasSonCerradasYElModoSeguroSoloBloqueaElDisparo() {
        let orden = disparo(.pestana, "4E1C", ocioso: false)
        #expect(OrdenBackend(argv: orden.argumentos) == orden)
        #expect(OrdenBackend(argv: OrdenBackend.autoaprovisionObservar(desde: 7).argumentos)
            == .autoaprovisionObservar(desde: 7))
        for argv in [["autoaprovision", "disparar", "--motivo", "reintento", "--ventana", "v", "--ocioso", "si", "--json"],
                     ["autoaprovision", "disparar", "--motivo", "ocio", "--ventana", "v", "--ocioso", "quizá", "--json"],
                     ["autoaprovision", "observar", "--desde", "-1", "--json"],
                     ["autoaprovision", "aplicar", "--json"]] {
            #expect(OrdenBackend(argv: argv) == nil)
        }
        #expect(ModoSeguro.bloqueaOrden(orden))
        #expect(!ModoSeguro.bloqueaOrden(.autoaprovisionObservar(desde: 0)))
    }

    /// Vía real: `BackendProcessRunner` contra `modelos-control` de otra copia con `automatico()` doblado
    /// que tarda más que el disparo. `BRIDA_E2E_AUTOAPROVISION` es la carpeta preparada por el guion.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BRIDA_E2E_AUTOAPROVISION"] != nil))
    func elRunnerRealRecibeLaDecisionSinEsperarLaPasada() async throws {
        let entornoPrueba = ProcessInfo.processInfo.environment
        let base = try #require(entornoPrueba["BRIDA_E2E_AUTOAPROVISION"])
        let tmp = try #require(entornoPrueba["BRIDA_TMP"])
        let cliente = BackendCliente(ejecutor: BackendProcessRunner(configuracion: .init(
            binario: URL(fileURLWithPath: base + "/copia/bin/modelos-control"),
            entornoBase: ["HOME": base + "/casa", "BRIDA_TMP": tmp, "GESTOR_PRUEBA": base,
                          "GESTOR_LIB": base + "/copia"],
            reenviaAislamientoPrueba: true)))
        let emisor = AlmacenAutoaprovision(cliente: cliente)
        // El doble espera a `seguir`: responder «revisando» prueba que el CLI no aguarda a la pasada.
        await emisor.emitir(.abrirEstudio, ventana: UUID().uuidString, trabajoPropio: false)?.value
        #expect(emisor.fase == .revisando)
        // Una segunda ventana no lanza otra pasada simultánea.
        let segunda = try await cliente.dispararAutoaprovision(.pestana, ventana: "otra", ocioso: true)
        #expect(segunda.estado == "ocupado")
        FileManager.default.createFile(atPath: base + "/seguir", contents: nil)
        await emisor.observador?.value
        #expect(emisor.lectura == "1 actualización preparada")
        let llamadas = try String(contentsOfFile: base + "/llamadas", encoding: .utf8)
        #expect(llamadas.split(separator: "\n") == ["True False", "True False"])
    }
}
