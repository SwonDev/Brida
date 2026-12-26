//
//  LoteDescargaTests.swift — descargar de una vez lo que falta para algo que aún no está instalado
//

import Foundation
import GestorModelosCore
import Synchronization
import Testing
@testable import GestorModelos

@Suite("Descarga conjunta", .estadoDePruebaPropio) @MainActor
struct LoteDescargaTests {
    nonisolated private static let preparado = #"""
    {"version_contrato": 1, "estado": "preparado", "titulo": "Fish Realtime1-Mini", "bytes": 30, "grupo_id": "0123456789abcdef",
     "confirmacion": {"requerida": true, "huella": "sha256:lote", "confirmado": false},
     "faltan": [{"nombre": "a", "carpeta": null, "repo": "org/a", "ruta": null, "bytes": 30}],
     "condiciones": [{"repo": "org/a", "licencia": "Licencia A", "url": "https://huggingface.co/org/a/blob/main/LICENSE",
                      "uso_comercial": "con_limite", "acceso": true},
                     {"repo": "org/b", "licencia": "Licencia B", "url": "http://sitio.example/b", "uso_comercial": "raro", "acceso": false}]}
    """#
    nonisolated private static let aceptado = #"""
    {"version_contrato": 1, "estado": "aceptado", "grupo_id": "0123456789abcdef",
     "planes": [{"plan_id": "p1", "huella": "h1", "repo": "org/a", "archivo": "a", "bytes": 30}],
     "trabajos": [{"plan_id": "p1", "job_id": "descarga-1", "archivo": "a", "error": null}]}
    """#
    nonisolated private static let completo = #"{"version_contrato": 1, "estado": "completo", "titulo": "Fish Realtime1-Mini"}"#

    @Test("Se comprueba, se descarga con una confirmación y se vuelve a comprobar")
    func recorrido() async throws {
        let ejecutor = EjecutorLote()
        var terminado = try Fixture.objeto("ejecucion_exito")
        terminado["estado"] = "completado"
        let trabajo = try Fixture.datos(terminado)
        ejecutor.responder = { orden, entrada in
            switch orden {
            case .generarComponentes where entrada?["grupo_id"] != nil: Data(Self.aceptado.utf8)
            case .generarComponentes: Data((ejecutor.trabajoVisto ? Self.completo : Self.preparado).utf8)
            case .trabajoEstado: trabajo
            default: throw DobleAlmacenError.sinRespuesta(orden)
            }
        }
        let almacen = AlmacenLoteDescarga(lote: LoteBrida.fish, cliente: BackendCliente(ejecutor: ejecutor),
                                          firmador: FirmadorFalsoBrida(), pausa: .zero)
        #expect(!almacen.falta)
        await almacen.comprobar()
        #expect(almacen.falta)
        #expect(almacen.sePuedeDescargar)
        #expect(ejecutor.entradas.first?["lote"] == "fish-realtime")

        await almacen.descargar()
        await almacen.seguimiento?.value
        #expect(ejecutor.entradas.contains { $0["grupo_id"] == "0123456789abcdef" })
        #expect(almacen.completo)
        #expect(!almacen.falta)
        #expect(almacen.trabajos.isEmpty)
        #expect(almacen.error == nil)
    }

    @Test("Empieza sola solo si nada pide aceptar condiciones ni limita su uso", arguments: [
        (#""uso_comercial": "libre", "acceso": false"#, true), (#""uso_comercial": "libre", "acceso": true"#, false),
        (#""uso_comercial": "con_limite", "acceso": false"#, false), (#""uso_comercial": "no", "acceso": false"#, false),
    ])
    func empiezaSola(condicion: String, sola: Bool) async {
        let ejecutor = EjecutorLote()
        ejecutor.responder = { _, _ in
            Data(#"""
            {"version_contrato": 1, "estado": "preparado", "titulo": "Voz", "bytes": 30, "grupo_id": "0123456789abcdef",
             "confirmacion": {"requerida": true, "huella": "sha256:lote", "confirmado": false},
             "faltan": [{"nombre": "a", "carpeta": null, "repo": "org/a", "ruta": null, "bytes": 30}],
             "condiciones": [{"repo": "org/a", "licencia": "Apache-2.0", "url": "https://huggingface.co/org/a", \#(condicion)}]}
            """#.utf8)
        }
        let almacen = AlmacenLoteDescarga(lote: LoteBrida.vozAsistente, cliente: BackendCliente(ejecutor: ejecutor),
                                          firmador: FirmadorFalsoBrida(), pausa: .zero)
        #expect(!almacen.puedeEmpezarSola)
        await almacen.comprobar()
        #expect(almacen.sePuedeDescargar && almacen.puedeEmpezarSola == sola)
    }

    @Test("Un fallo se cuenta y no deja descargar con la confirmación gastada")
    func fallo() async throws {
        let ejecutor = EjecutorLote()
        ejecutor.responder = { _, entrada in
            Data((entrada?["grupo_id"] == nil ? Self.preparado
                : #"{"version_contrato": 1, "estado": "error", "error": {"codigo": "grupo", "mensaje": "grupo caducado"}}"#).utf8)
        }
        let almacen = AlmacenLoteDescarga(lote: LoteBrida.fish, cliente: BackendCliente(ejecutor: ejecutor),
                                          firmador: FirmadorFalsoBrida(), pausa: .zero)
        await almacen.comprobar()
        await almacen.descargar()
        #expect(almacen.error?.isEmpty == false)
        #expect(!almacen.sePuedeDescargar)
    }

    @Test("Si falta aceptar la licencia, el motivo y las condiciones se ven a la vez")
    func sinAcceso() async {
        let ejecutor = EjecutorLote()
        ejecutor.responder = { _, _ in
            Data(#"""
            {"version_contrato": 1, "estado": "error", "error": {"codigo": "plan", "mensaje": "a: acepta las condiciones"}, "bytes": 0,
             "faltan": [{"nombre": "a", "repo": "org/a", "bytes": 30}],
             "condiciones": [{"repo": "org/a", "licencia": "Licencia A", "url": null, "uso_comercial": "no", "acceso": true}]}
            """#.utf8)
        }
        let almacen = AlmacenLoteDescarga(lote: LoteBrida.fish, cliente: BackendCliente(ejecutor: ejecutor), firmador: FirmadorFalsoBrida())
        await almacen.comprobar()
        #expect(almacen.error?.isEmpty == false)
        #expect(almacen.respuesta?.condiciones.first?.paginaRepo != nil)
        #expect(!almacen.sePuedeDescargar && !almacen.completo)
    }

    @Test("Las condiciones solo enlazan a Hugging Face y un uso desconocido no se da por permitido")
    func condiciones() throws {
        let condiciones = try JSONDecoder().decode(RespuestaComponentes.self, from: Data(Self.preparado.utf8)).condiciones
        #expect(condiciones.map(\.usoComercial) == [.conLimite, .desconocido])
        #expect(condiciones[0].paginaRepo?.absoluteString == "https://huggingface.co/org/a")
        #expect(condiciones[0].urlLicencia != nil)
        #expect(condiciones[1].urlLicencia == nil)
    }

    @Test("Fish viaja con su texto y Haru, sin campos de más", arguments: ConversadorVoz.allCases.filter(\.usaGrabacion))
    func entradaConversacion(conversador: ConversadorVoz) throws {
        let entrada = EntradaHaruServicio(referencia: "/r.wav", consentimiento: "propia", conversador: conversador,
                                          textoReferencia: "Good afternoon.")
        let objeto = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(entrada)) as? [String: Any])
        #expect(objeto["modelo"] as? String == (conversador == .fish ? "fish" : nil))
        #expect(objeto["texto_referencia"] as? String == (conversador == .fish ? "Good afternoon." : nil))
    }

    nonisolated private static let sinMotor = #"""
    {"version_contrato": 1, "estado": "preparado", "titulo": "SherryOmni 1.0", "motor_falta": "llamacpp-sherry", "bytes": 0, "grupo_id": null}
    """#

    @Test("Si solo falta el motor, la misma pulsación lo instala con su propia firma", arguments: [true, false])
    func motorQueFalta(sale: Bool) async throws {
        let ejecutor = EjecutorLote()
        var propuesta = try Fixture.objeto("motor_propuesta"), job = try Fixture.objeto("instalacion_exito")
        propuesta["veto"] = nil
        job["estado"] = sale ? "completado" : "fallido"
        let (datosPropuesta, datosJob) = (try Fixture.datos(propuesta), try Fixture.datos(job))
        ejecutor.responder = { orden, _ in
            switch orden {
            case .generarComponentes: Data((sale && ejecutor.ordenes.contains(.motorInstalarConfirmar) ? Self.completo : Self.sinMotor).utf8)
            case .motorInstalarPropuesta: datosPropuesta
            case .motorInstalarConfirmar, .motorInstalarEstado: datosJob
            default: throw DobleAlmacenError.sinRespuesta(orden)
            }
        }
        let firmador = FirmadorFalsoBrida()
        let almacen = AlmacenLoteDescarga(lote: LoteBrida.sherry, cliente: BackendCliente(ejecutor: ejecutor), firmador: firmador,
                                          motor: AlmacenInstalacionMotor(ejecutor: ejecutor, firmador: firmador), pausa: .milliseconds(5))
        await almacen.comprobar()
        #expect(almacen.falta && almacen.sePuedeDescargar && !almacen.completo)
        await almacen.descargar()
        await almacen.seguimiento?.value
        #expect(ejecutor.ordenes.contains(.motorInstalarPropuesta("llamacpp-sherry")))
        #expect(almacen.completo == sale && !almacen.descargando)
        #expect((almacen.error == nil) == sale)
    }

    @Test("SherryOmni solo se ofrece donde cabe y viaja sin grabación")
    func sherry() throws {
        #expect(ConversadorVoz.disponibles(memoria: 128 << 30) == [.sherry, .haru, .fish])
        #expect(ConversadorVoz.disponibles(memoria: 32 << 30) == [.haru, .fish])
        let objeto = try #require(try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(EntradaConversacionSherry(voz: .alba, sistema: "Sé breve."))) as? [String: Any])
        #expect(objeto as NSDictionary == ["version_contrato": 1, "modelo": "sherry", "contesta": "sherry", "voz": "alba", "sistema": "Sé breve."])
    }

    @Test("Mientras se prepara, enseña cuánto lleva y se puede dejar")
    func preparando() async throws {
        let ejecutor = EjecutorLote()
        ejecutor.responder = { _, _ in
            Data(#"{"version_contrato": 1, "estado": "aplazado", "aplazado": {"motivo": "42 %", "preparando": 0.42}}"#.utf8)
        }
        let almacen = AlmacenVozTiempoReal(cliente: BackendCliente(ejecutor: ejecutor), pausaPreparacion: .milliseconds(5))
        (almacen.conversador, almacen.fase) = (.sherry, .iniciando)
        let espera = Task { try await almacen.iniciarSherry() }
        for _ in 0..<400 where almacen.preparando == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(almacen.preparando == 0.42)
        almacen.dejarDePreparar()
        await #expect(throws: CancellationError.self) { try await espera.value }
        #expect(almacen.preparando == nil)

        // Lo mismo al salir de la pantalla: nada vuelve a pedirse, ni se abre el micrófono después.
        almacen.fase = .iniciando
        let otra = Task { try await almacen.iniciarSherry() }
        for _ in 0..<400 where almacen.preparando == nil { try await Task.sleep(for: .milliseconds(5)) }
        await almacen.parar()
        await #expect(throws: CancellationError.self) { try await otra.value }
        #expect(almacen.fase == .parado && !almacen.grabando)
    }

    @Test("Con Sherry, lo oído y lo dicho quedan en la conversación y el silencio no cuenta como voz")
    func conversacionSherry() async {
        let almacen = AlmacenVozTiempoReal(cliente: BackendCliente(ejecutor: EjecutorLote()))
        (almacen.modo, almacen.conversador, almacen.fase) = (.conversacion, .sherry, .escuchando)
        func trama(_ valor: Float) -> Data { Array(repeating: valor, count: 3_200).withUnsafeBytes { Data($0) } }
        await almacen.recibir(.audio(trama(0)))
        #expect(almacen.fase == .escuchando)
        await almacen.recibir(.oido("¿Qué hora es?", turno: 1))
        #expect(almacen.fase == .procesando)
        await almacen.recibir(.textoParcial("Son las tres."))
        await almacen.recibir(.audio(trama(0.3)))
        #expect(almacen.fase == .hablando && almacen.latenciasConversacionMs.count == 1)
        await almacen.recibir(.acaba(turno: 1, parte: 0, entera: true))
        #expect(almacen.fase == .escuchando && almacen.turnos.map(\.texto) == ["¿Qué hora es?", "Son las tres."])
    }

    @Test("Sin el texto de la grabación, Fish no llega a arrancar")
    func fishSinTexto() async {
        let ejecutor = EjecutorLote()
        let almacen = AlmacenVozTiempoReal(cliente: BackendCliente(ejecutor: ejecutor))
        almacen.modo = .conversacion
        almacen.conversador = .fish
        almacen.consentimiento = .propia
        almacen.referencia = ArchivoAudioVozState(id: "r", ruta: "/r.wav", nombre: "r.wav", bytes: 1, formato: .wav,
                                                  desdeGaleria: true, temporal: false)
        await almacen.iniciar()
        #expect(almacen.fase == .error)
        #expect(almacen.aviso == TextosZona02d.t("voz.tiempo-real.fish-necesita-el-texto"))
        #expect(ejecutor.ordenes.isEmpty)
    }
}

nonisolated final class EjecutorLote: EjecutorBackend, @unchecked Sendable {
    private let estado = Mutex<(ordenes: [OrdenBackend], entradas: [[String: String]], crudas: [Data])>(([], [], []))
    var responder: @Sendable (OrdenBackend, [String: String]?) throws -> Data = { orden, _ in
        throw DobleAlmacenError.sinRespuesta(orden)
    }

    var ordenes: [OrdenBackend] { estado.withLock { $0.ordenes } }
    var entradas: [[String: String]] { estado.withLock { $0.entradas } }
    /// Las peticiones completas, no solo sus textos.
    var cuerpos: [[String: Any]] {
        estado.withLock { $0.crudas }.compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
    var trabajoVisto: Bool { ordenes.contains { if case .trabajoEstado = $0 { true } else { false } } }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        let objeto = jsonStdin.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let textos = objeto?.compactMapValues { $0 as? String }
        estado.withLock {
            $0.ordenes.append(orden)
            if let textos { $0.entradas.append(textos) }
            if let jsonStdin { $0.crudas.append(jsonStdin) }
        }
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: try responder(orden, textos))
    }
}
