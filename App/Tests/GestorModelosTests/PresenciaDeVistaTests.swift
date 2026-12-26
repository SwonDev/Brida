import Foundation
@testable import GestorModelosCore
import SwiftUI
import Synchronization
import Testing
@testable import GestorModelos

/// Una pantalla que se cambia por otra copia de sí misma, como al cambiar de idioma, o que se cierra.
@MainActor
@Observable
private final class Escenario {
    var copia = 0
    var abierta = true
}

private struct Pantalla<Contenido: View>: View {
    let escenario: Escenario
    @ViewBuilder let contenido: () -> Contenido

    var body: some View {
        if escenario.abierta { contenido().id(escenario.copia) } else { Color.clear }
    }
}

/// La misma pantalla en dos ventanas; solo una es la activa.
@MainActor
@Observable
private final class DosVentanas {
    var primera = ScenePhase.active
    var segunda = ScenePhase.inactive
}

private struct EnDosVentanas: View {
    let ventanas: DosVentanas
    let presencia: PresenciaDeVista
    let alCambiar: (Bool) -> Void

    var body: some View {
        HStack {
            Text(verbatim: "1").presencia(en: presencia, alCambiarActiva: alCambiar, alIrse: {}).environment(\.scenePhase, ventanas.primera)
            Text(verbatim: "2").presencia(en: presencia, alCambiarActiva: alCambiar, alIrse: {}).environment(\.scenePhase, ventanas.segunda)
        }
    }
}

/// Contesta cuando se le deja y, como el de verdad, falla si quien preguntó ya no está.
private final class EjecutorRetenible: EjecutorBackend {
    private let datos: Data, paso: AsyncStream<Void>, sigue: AsyncStream<Void>.Continuation
    init(_ datos: Data) {
        self.datos = datos
        (paso, sigue) = AsyncStream<Void>.makeStream()
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        for await _ in paso {}
        if Task.isCancelled { throw RunnerError.cancelado }
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
    }

    func soltar() { sigue.finish() }
}

/// Responde siempre lo mismo y, como el de verdad, no lanza nada desde una tarea cancelada.
private struct EjecutorCancelable: EjecutorBackend {
    let respuesta: @Sendable (OrdenBackend) -> String
    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        if Task.isCancelled { throw RunnerError.cancelado }
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(respuesta(orden).utf8))
    }
}

private struct SinCache: LectorRecomendaciones {
    func caché() throws -> CacheRecomendaciones { throw ErrorLocal.ausente("recomendaciones.json") }
}

private final class SenalesCancelables: LectorSenalesRecomendaciones {
    /// Si a la lectura le tocó una tarea ya cancelada; nada si aún no se ha leído.
    let cortada = Mutex<Bool?>(nil)
    func leer() async throws -> CacheRecomendaciones {
        cortada.withLock { $0 = Task.isCancelled }
        throw CancellationError()
    }
}

@Suite("Una pantalla que se cambia por otra copia no para lo que comparten", .estadoCompartidoEnSerie)
@MainActor
struct PresenciaDeVistaTests {
    private nonisolated static func trabajo(_ id: String, _ tipo: String, _ estado: String) -> String {
        """
        {"version_contrato":1,"job_id":"\(id)","tipo":"\(tipo)","estado":"\(estado)","progreso":null,
         "red":{"usa":false,"proveedores":[],"peticiones_estimadas":0,"coste_conocido":"local"},"lee_llavero":false,
         "propagacion":{"automatizacion":null,"estado":"no_aplica","destinos":[],"iniciada_por_app":false},
         "cancelable":false,"aplazado":null,"error":null}
        """
    }

    @Test("Solo se da por cerrada cuando no queda ninguna copia")
    func soloLaUltima() async {
        let escenario = Escenario(), presencia = PresenciaDeVista()
        var apariciones = 0, cierres = 0
        let vista = VistaPulsable(Pantalla(escenario: escenario) {
            Text(verbatim: "x").presencia(en: presencia, alAparecer: { apariciones += 1 }, alIrse: { cierres += 1 })
        }, alto: 100)
        defer { vista.cerrar() }
        #expect(await esperarConPlazo { apariciones == 1 })
        escenario.copia += 1
        #expect(await esperarConPlazo { apariciones == 2 })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(presencia.hay && cierres == 0)
        escenario.abierta = false
        #expect(await esperarConPlazo { cierres == 1 })
        #expect(!presencia.hay)
    }

    @Test("Con la pantalla en dos ventanas, que una pierda el foco no para a la que lo gana")
    func dosVentanas() async {
        let ventanas = DosVentanas(), presencia = PresenciaDeVista()
        var avisos: [Bool] = []
        let vista = VistaPulsable(EnDosVentanas(ventanas: ventanas, presencia: presencia) { avisos.append($0) }, alto: 100)
        defer { vista.cerrar() }
        #expect(await esperarConPlazo { presencia.hay })
        ventanas.segunda = .active
        #expect(await esperarConPlazo { avisos.count == 1 })
        ventanas.primera = .inactive
        #expect(await esperarConPlazo { avisos.count == 2 })
        #expect(avisos == [true, true])
        ventanas.segunda = .background
        #expect(await esperarConPlazo { avisos.last == false }, "sin ninguna activa sí se para")
    }

    @Test("Cambiar de idioma mientras el Estudio carga no deja la pantalla nueva sin datos", arguments: ModalidadCargada.allCases)
    func cargaCompartida(_ modalidad: ModalidadCargada) async throws {
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("carga-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let ejecutor = EjecutorRetenible(try modalidad.datos())
        let a = AlmacenesEstudio.propios(en: carpeta, cliente: BackendCliente(ejecutor: ejecutor))
        let cargar: @MainActor () async -> Void = {
            switch modalidad {
            case .estudio: await a.estudio.cargar()
            case .voz: await a.voz.cargar()
            case .tresD: await a.tresD.cargar()
            case .texto: await a.texto.cargar()
            }
        }
        /// Si está cargando y si ya está lista.
        let como: @MainActor () -> (Bool, Bool) = {
            switch modalidad {
            case .estudio: (a.estudio.carga == .cargando, a.estudio.carga == .listo)
            case .voz: (a.voz.carga == .cargando, a.voz.carga == .listo)
            case .tresD: (a.tresD.carga == .cargando, a.tresD.carga == .listo)
            case .texto: (a.texto.carga == .cargando, a.texto.carga == .listo)
            }
        }
        let primera = Task { await cargar() }
        #expect(await esperarConPlazo { como().0 })
        let segunda = Task { await cargar() }
        await Task.yield()
        primera.cancel()
        ejecutor.soltar()
        await segunda.value
        #expect(como().1)
    }

    enum ModalidadCargada: CaseIterable {
        case estudio, voz, tresD, texto
        func datos() throws -> Data {
            switch self {
            case .estudio: try Fixture.datos("estudio_recursos_reales")
            case .voz: try Fixture.datos("recursos_voz_real")
            case .tresD: try Fixture.datos("recursos_3d_real")
            case .texto: Data(RespuestasTextoFixture.estado.utf8)
            }
        }
    }

    @Test("Cambiar de idioma con una voz creándose no la deja sin seguir, y cerrar la pantalla sí")
    func vozEnMarcha() async throws {
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("presencia-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let entorno = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: carpeta)
        defer { RegistroIdiomaActivo.compartido.restablecer() }
        let voz = AlmacenEstudioVoz(cliente: BackendCliente(ejecutor: EjecutorCancelable { _ in "{}" }), raizGaleria: carpeta,
                                    estilos: AlmacenEstilosEstudio(soloMemoria: true))
        voz.recursos = try Fixture.decodificar(RespuestaRecursosVoz.self, "recursos_voz_real")
        voz.carga = .listo
        voz.elegir(modo: "tts")
        voz.trabajo = TrabajoVozState(jobId: "v1", estado: "ejecutando", salidas: [])
        let estudio = EscenasEstudio.almacen(try Fixture.decodificar(RespuestaRecursosGenerar.self, "estudio_recursos_reales"), en: carpeta)
        let escenario = Escenario()
        let vista = VistaPulsable(entorno.raiz { Pantalla(escenario: escenario) { EstudioVoz(almacen: voz, estudio: estudio) } }, alto: 780)
        defer { vista.cerrar() }
        #expect(await esperarConPlazo { voz.observador != nil })
        escenario.copia += 1
        try await Task.sleep(for: .milliseconds(500))
        #expect(voz.observador != nil, "la copia que se va no para el seguimiento de la que llega")
        escenario.abierta = false
        #expect(await esperarConPlazo { voz.observador == nil }, "con la pantalla cerrada no se pregunta nada")
    }

    @Test("Con 3D cerrado no se pregunta por lo que se está creando; al volver, sí")
    func tresDCerrado() async throws {
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("presencia-3d-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let entorno = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: carpeta)
        defer { RegistroIdiomaActivo.compartido.restablecer() }
        let almacen = AlmacenEstudio3D(cliente: BackendCliente(ejecutor: EjecutorCancelable { _ in
            #"{"version_contrato":1,"job_id":"t1","estado":"ejecutando","salidas":[]}"#
        }), raizGaleria: carpeta)
        almacen.carga = .listo
        almacen.trabajo = Trabajo3DState(jobId: "t1", estado: "ejecutando", salidas: [])
        let escenario = Escenario()
        let vista = VistaPulsable(entorno.raiz { Pantalla(escenario: escenario) { Estudio3D(almacen: almacen) } }, alto: 780)
        defer { vista.cerrar() }
        #expect(await esperarConPlazo { almacen.observador != nil })
        escenario.copia += 1
        try await Task.sleep(for: .milliseconds(500))
        #expect(almacen.observador != nil)
        escenario.abierta = false
        #expect(await esperarConPlazo { almacen.observador == nil })
        escenario.abierta = true
        #expect(await esperarConPlazo { almacen.observador != nil })
    }

    @Test("Irse de Voz y volver mientras suelta el micrófono no para lo que hay en marcha")
    func vozQueVuelve() async {
        let voz = AlmacenEstudioVoz(raizGaleria: FileManager.default.temporaryDirectory)
        voz.trabajo = TrabajoVozState(jobId: "v1", estado: "ejecutando", salidas: [])
        voz.alAparecer()
        voz.presencia.aparece(UUID())
        await voz.alSalir()
        #expect(voz.observador != nil)
        voz.detenerObservador()
    }

    @Test("Volver a Recomendados sigue la búsqueda que estaba en marcha, y al acabar ya no se pregunta")
    func recomendadosReanuda() async {
        let almacen = AlmacenRecomendados(ejecutor: EjecutorCancelable { _ in
            Self.trabajo("r1", "refrescar_recomendaciones", "cancelado")
        })
        almacen.intervaloObservacion = .milliseconds(5)
        almacen.trabajo = TrabajoRefresco(jobId: "r1", estado: "ejecutando")
        almacen.detenerObservador()
        almacen.alAparecer()
        #expect(await esperarConPlazo { almacen.trabajo?.esTerminal == true })
        #expect(almacen.errorRefresco == nil && almacen.observador == nil, "\(almacen.errorRefresco ?? "")")
        almacen.alAparecer()
        #expect(almacen.observador == nil, "sin nada en marcha no se sondea")
    }

    @Test("Al acabar la búsqueda de Recomendados se leen también sus señales")
    func recomendadosQueAcaban() async {
        let lector = SenalesCancelables()
        let almacen = AlmacenRecomendados(lector: SinCache(), lectorSenales: lector, ejecutor: EjecutorCancelable { _ in
            Self.trabajo("r1", "refrescar_recomendaciones", "completado")
        })
        almacen.intervaloObservacion = .milliseconds(5)
        almacen.trabajo = TrabajoRefresco(jobId: "r1", estado: "ejecutando")
        almacen.alAparecer()
        #expect(await esperarConPlazo { lector.cortada.withLock { $0 } != nil })
        #expect(lector.cortada.withLock { $0 } == false)
    }

    @Test("Salir de Motores a mitad de una medida no la da por fallida; al volver se sigue")
    func medidaEnMarcha() async {
        let almacen = AlmacenBenchmarks(ejecutor: EjecutorCancelable { _ in
            Self.trabajo("b1", "benchmark", "ejecutando")
        }, avisar: { _, _ in })
        almacen.intervaloObservacion = .seconds(60)
        almacen.trabajo = JobBenchmark(jobId: "b1", estado: .ejecutando, progreso: nil, cancelable: true)
        almacen.fase = .ejecutando
        almacen.alAparecer()
        let seguimiento = almacen.observador
        #expect(seguimiento != nil)
        try? await Task.sleep(for: .milliseconds(100))   // que esté esperando para volver a preguntar
        almacen.detenerObservador()
        await seguimiento?.value
        #expect(almacen.fase == .ejecutando && almacen.errorTexto == nil)
        almacen.alAparecer()
        #expect(almacen.observador != nil)
        almacen.detenerObservador()
    }

    @Test("Al acabar una medida se ve su resultado, no un error de lectura")
    func medidaQueAcaba() async {
        let almacen = AlmacenBenchmarks(ejecutor: EjecutorCancelable { orden in
            orden == .benchmarkHistorial
                ? #"{"version_contrato":1,"ejecuciones":[],"trabajos":[]}"#
                : Self.trabajo("b1", "benchmark", "completado")
        }, avisar: { _, _ in })
        almacen.intervaloObservacion = .milliseconds(5)
        almacen.trabajo = JobBenchmark(jobId: "b1", estado: .ejecutando, progreso: nil, cancelable: true)
        almacen.fase = .ejecutando
        almacen.alAparecer()
        #expect(await esperarConPlazo { almacen.fase != .ejecutando })
        #expect(almacen.fase == .listo && almacen.errorTexto == nil && almacen.historial != nil, "\(almacen.errorTexto ?? "")")
    }

    @Test("Cerrar el Asistente mientras carga no lo deja en error: al volver está leído")
    func chatCerradoMientrasCarga() async {
        let servicio = ChatDeMuestra(), (paso, sigue) = AsyncStream<Void>.makeStream()
        servicio.alConsultarEstado = { for await _ in paso {} }
        let almacen = AlmacenChatVLM(transporte: servicio, repositorio: AsistenteSinModeloPorDefectoTests.RepositorioMemoria(),
                                     harnessesAptos: [], pararControlMac: {}, centro: NotificationCenter())
        let primera = Task { await almacen.cargar() }
        #expect(await esperarConPlazo { almacen.estado == .cargando })
        primera.cancel()
        let vuelta = Task { await almacen.cargar(); return almacen.servicio != nil }
        #expect(await esperarConPlazo { almacen.lecturasEsperando == 1 },
                "quien vuelve espera a la lectura en marcha")
        sigue.finish()
        #expect(await vuelta.value, "quien vuelve espera a la lectura en marcha")
        #expect(almacen.estado == .listo)
    }
}
