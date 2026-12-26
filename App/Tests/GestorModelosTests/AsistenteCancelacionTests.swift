//
//  AsistenteCancelacionTests.swift — turno cancelado, tarjetas vigentes, conversación y ganchos E2E
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

nonisolated private final class RepositorioTurnosMemoria: RepositorioConversacionesVLM, @unchecked Sendable {
    let guardadas: [ConversacionVLM]
    init(_ guardadas: [ConversacionVLM] = []) { self.guardadas = guardadas }
    func cargar() throws -> [ConversacionVLM] { guardadas }
    func guardar(_ conversacion: ConversacionVLM) throws {}
    func borrar(id: UUID) throws {}
}

/// Transporte que emite lo que el test indica. `alDetener` son eventos que llegan justo al cortar,
/// como un búfer ya recibido: no deben crear ninguna tarjeta.
nonisolated private final class TransporteControlado: TransporteChat, @unchecked Sendable {
    private(set) var continuacion: AsyncThrowingStream<EventoChatVLM, Error>.Continuation?
    var alDetener: [EventoChatVLM] = []

    func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
        AsyncThrowingStream { continuacion in self.continuacion = continuacion }
    }

    func detener() async {
        for evento in alDetener { continuacion?.yield(evento) }
    }
}

/// Transporte que entrega una lista fija de eventos y termina.
nonisolated private final class TransporteFijo: TransporteChat, @unchecked Sendable {
    let eventos: [EventoChatVLM]
    init(_ eventos: [EventoChatVLM]) { self.eventos = eventos }

    func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
        AsyncThrowingStream { continuacion in
            for evento in eventos { continuacion.yield(evento) }
            continuacion.finish()
        }
    }

    func detener() async {}
}

private let finVacio = EventoChatVLM.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: nil))
private let resultadoPendiente = #"{"estado":"pendiente_confirmacion","confirmacion":{"id":"abcdefghijklmnop1234","impacto":"Abre la sección «Motores» en Brida.","nivel":"accion","objetivo":"motores"}}"#
private let resultadoDenegado = #"{"estado":"denegada","motivo":"Brida no abre esa sección."}"#
private let resultadoEjecutado = #"{"estado":"ejecutada"}"#

@MainActor
private func esperarA(_ condicion: () -> Bool) async {
    _ = await esperarConPlazo(cada: .milliseconds(2)) { condicion() }
}

@Suite("Asistente · turno cancelado y estado limpio", .estadoDePruebaPropio)
@MainActor
struct AsistenteCancelacionTests {

    @Test("un turno detenido no crea tarjetas aunque llegue un resultado con confirmación al cortar")
    func detenerDescartaEventosTardios() async {
        let transporte = TransporteControlado()
        let almacen = AlmacenChatVLM(transporte: transporte, repositorio: RepositorioTurnosMemoria())
        almacen.modelo = "vlm-1"
        almacen.texto = "Abre Motores"
        transporte.alDetener = [
            .llamadaHerramienta(nombre: "mcp__brida_ui_navegar", argumentos: "{}"),
            .resultadoHerramienta(nombre: "mcp__brida_ui_navegar", resultado: resultadoPendiente)
        ]
        let envio = Task { await almacen.enviar() }
        await esperarA { almacen.estado == .enviando }
        transporte.continuacion?.yield(.texto("Voy"))
        await almacen.detener()
        transporte.continuacion?.finish()
        await envio.value
        #expect(almacen.confirmaciones.isEmpty)
        #expect(almacen.herramientasEnCurso.isEmpty)
        #expect(almacen.estado == .detenido)
    }

    @Test("cancelar sin ningún texto deja una marca visible en la conversación")
    func cancelarSinTextoDejaMarca() async {
        let transporte = TransporteControlado()
        let almacen = AlmacenChatVLM(transporte: transporte, repositorio: RepositorioTurnosMemoria())
        almacen.modelo = "vlm-1"
        almacen.texto = "¿Qué hay?"
        let envio = Task { await almacen.enviar() }
        await esperarA { almacen.estado == .enviando }
        await almacen.detener()
        transporte.continuacion?.finish()
        await envio.value
        let ultimo = almacen.conversacionActiva?.mensajes.last
        #expect(ultimo?.rol == .modelo)
        #expect(ultimo?.detenido == true)
        #expect(ultimo?.texto.isEmpty == true)
        #expect(almacen.estado == .detenido)
    }

    @Test("el estado denegado solo aparece si la última llamada se denegó")
    func denegadoSoloSiLaUltimaFalla() async {
        let almacen = AlmacenChatVLM(transporte: TransporteFijo([
            .llamadaHerramienta(nombre: "mcp__brida_ui_navegar", argumentos: "{}"),
            .resultadoHerramienta(nombre: "mcp__brida_ui_navegar", resultado: resultadoDenegado),
            .llamadaHerramienta(nombre: "mcp__brida_estado", argumentos: "{}"),
            .resultadoHerramienta(nombre: "mcp__brida_estado", resultado: resultadoEjecutado),
            finVacio
        ]), repositorio: RepositorioTurnosMemoria())
        almacen.modelo = "vlm-1"
        almacen.texto = "Mira Motores y el estado"
        await almacen.enviar()
        #expect(almacen.estado == .listo)
        #expect(almacen.conversacionActiva?.mensajes.last?.texto ==
                "Brida denegó al menos una acción. La acción denegada no se aplicó.")
    }

    @Test("el estado denegado aparece cuando la última llamada se deniega")
    func denegadoSiLaUltimaSeDeniega() async {
        let almacen = AlmacenChatVLM(transporte: TransporteFijo([
            .llamadaHerramienta(nombre: "mcp__brida_estado", argumentos: "{}"),
            .resultadoHerramienta(nombre: "mcp__brida_estado", resultado: resultadoEjecutado),
            .llamadaHerramienta(nombre: "mcp__brida_ui_navegar", argumentos: "{}"),
            .resultadoHerramienta(nombre: "mcp__brida_ui_navegar", resultado: resultadoDenegado),
            finVacio
        ]), repositorio: RepositorioTurnosMemoria())
        almacen.modelo = "vlm-1"
        almacen.texto = "Abre Inkling"
        await almacen.enviar()
        #expect(almacen.estado == .denegado("Brida no abre esa sección."))
    }

    @Test("la tarjeta de confirmación nombra la herramienta real que la pide")
    func tarjetaNombraLaHerramientaReal() async {
        let almacen = AlmacenChatVLM(transporte: TransporteFijo([
            .llamadaHerramienta(nombre: "mcp__brida_ui_navegar", argumentos: "{}"),
            .resultadoHerramienta(nombre: "mcp__brida_ui_navegar", resultado: resultadoPendiente),
            finVacio
        ]), repositorio: RepositorioTurnosMemoria())
        almacen.modelo = "vlm-1"
        almacen.texto = "Abre Motores"
        await almacen.enviar()
        #expect(almacen.confirmaciones.count == 1)
        #expect(almacen.confirmaciones.first?.herramienta == "mcp__brida_ui_navegar")
    }

    @Test("una conversación guardada vuelve con el modo y el modelo con los que se quedó, elija lo que elija la persona para las nuevas")
    func abrirConservaElModo() async {
        let conversacion = ConversacionVLM(titulo: "Antigua", modelo: "modelo-de-otro-harness")
        let almacen = AlmacenChatVLM(transporte: TransporteFijo([]),
                                     repositorio: RepositorioTurnosMemoria([conversacion]),
                                     harnessesAptos: [.omp])
        await almacen.cargar()
        await almacen.elegirHarness(.omp)
        almacen.abrir(conversacion.id)
        #expect(almacen.harness == nil && almacen.modelo == "modelo-de-otro-harness")
    }

    @Test("abrir una conversación en modo directo conserva su modelo")
    func abrirConservaElModeloDirecto() async {
        let conversacion = ConversacionVLM(titulo: "Directa", modelo: "vlm-1")
        let almacen = AlmacenChatVLM(transporte: TransporteFijo([]),
                                     repositorio: RepositorioTurnosMemoria([conversacion]))
        await almacen.cargar()
        almacen.abrir(conversacion.id)
        #expect(almacen.modelo == "vlm-1")
    }

    #if DEBUG
    @Test("los ganchos E2E solo existen en un bundle de pruebas y el endpoint debe ser local")
    func ganchosE2ESoloEnBundleDePruebas() {
        let argumentos = ["--e2e-endpoint-omp=http://127.0.0.1:65067/v1",
                          "--e2e-almacen-claves=/tmp/claves", "--e2e-recursos-mcp=/tmp/paquete",
                          "--e2e-directorio-datos=/volumen-simulado/DATOS_ANTIGUOS/Brida/builds/ranuras/3/almacen"]
        let entorno = ["BRIDA_BUILDS": "/volumen-simulado/DATOS_ANTIGUOS/Brida/builds"]
        let produccion = "dev.swon.brida"
        #expect(ModoE2EAsistente.valor("e2e-endpoint-omp", bundle: produccion, argumentos: argumentos) == nil)
        #expect(ModoE2EAsistente.endpointOmpE2E(bundle: produccion, argumentos: argumentos) == nil)
        #expect(ModoE2EAsistente.valor("e2e-recursos-mcp", bundle: produccion, argumentos: argumentos) == nil)
        #expect(ModoE2EAsistente.directorioDatosE2E(bundle: produccion, argumentos: argumentos, entorno: entorno) == nil)

        let pruebas = "dev.swon.brida.pruebas.3"
        #expect(ModoE2EAsistente.endpointOmpE2E(bundle: pruebas, argumentos: argumentos) == "http://127.0.0.1:65067/v1")
        #expect(ModoE2EAsistente.valor("e2e-recursos-mcp", bundle: pruebas, argumentos: argumentos) == "/tmp/paquete")
        #expect(ModoE2EAsistente.directorioDatosE2E(bundle: pruebas, argumentos: argumentos, entorno: entorno)
                == "/volumen-simulado/DATOS_ANTIGUOS/Brida/builds/ranuras/3/almacen")

        let rutaInsegura = ["--e2e-directorio-datos=/volumen-simulado/DATOS_ANTIGUOS/Brida/builds/ranuras/3/../4/almacen"]
        #expect(ModoE2EAsistente.directorioDatosE2E(bundle: pruebas, argumentos: rutaInsegura, entorno: entorno) == nil)

        let remoto = ["--e2e-endpoint-omp=https://ejemplo.com/v1"]
        #expect(ModoE2EAsistente.endpointOmpE2E(bundle: pruebas, argumentos: remoto) == nil)
    }
    #endif
}

/// Transporte con varios turnos: cada `responder` consume el siguiente guion.
nonisolated private final class TransporteSecuencia: TransporteChat, @unchecked Sendable {
    private var turnos: [(eventos: [EventoChatVLM], abierto: Bool)]
    private(set) var continuacion: AsyncThrowingStream<EventoChatVLM, Error>.Continuation?

    init(_ turnos: [(eventos: [EventoChatVLM], abierto: Bool)]) { self.turnos = turnos }

    func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
        let turno = turnos.isEmpty ? (eventos: [], abierto: false) : turnos.removeFirst()
        return AsyncThrowingStream { continuacion in
            self.continuacion = continuacion
            for evento in turno.eventos { continuacion.yield(evento) }
            if !turno.abierto { continuacion.finish() }
        }
    }

    func detener() async {}
}

private let llamadaPendienteOmp = EventoChatVLM.llamadaHerramienta(nombre: "mcp__brida_ui_navegar", argumentos: "{}")

@MainActor
private func almacenOmpDeTurnos(_ transporte: any TransporteChat) async -> AlmacenChatVLM {
    let confirmador = ConfirmadorAccionAsistente(
        firmante: FirmanteDecisionEd25519(almacen: AlmacenClaveFirmaBridaTemporal()),
        servidor: ServidorMCPBrida(python: "/usr/bin/python3", carpetaPaquete: "/tmp", entorno: [:]))
    let almacen = AlmacenChatVLM(transporte: TransporteFijo([]), repositorio: RepositorioTurnosMemoria(),
                                 harnessesAptos: [.omp], confirmador: confirmador,
                                 transporteHarness: transporte, modelosHarness: ["brida-sim"])
    await almacen.cargar()
    await almacen.elegirHarness(.omp)
    almacen.modelo = "brida-sim"
    return almacen
}

@Suite("Asistente · estado del harness omp limpio", .estadoDePruebaPropio)
@MainActor
struct AsistenteEstadoOmpTests {

    @Test("en modo omp, una tarjeta desaparece al empezar una conversación nueva")
    func tarjetaOmpSeLimpiaAlNuevaConversacion() async {
        let almacen = await almacenOmpDeTurnos(TransporteSecuencia([
            (eventos: [llamadaPendienteOmp, .resultadoHerramienta(nombre: "mcp__brida_ui_navegar", resultado: resultadoPendiente), finVacio], abierto: false),
        ]))
        almacen.texto = "Abre Motores"
        await almacen.enviar()
        #expect(almacen.confirmaciones.count == 1)
        almacen.nuevaConversacion()
        #expect(almacen.confirmaciones.isEmpty)
        #expect(almacen.herramientasEnCurso.isEmpty)
        #expect(almacen.errorConfirmacion == nil)
    }

    @Test("en modo omp, Detener deja sin tarjetas y ya no se pueden aprobar")
    func tarjetaOmpDeTurnoCanceladoNoSeAprueba() async {
        let transporte = TransporteSecuencia([
            (eventos: [llamadaPendienteOmp, .resultadoHerramienta(nombre: "mcp__brida_ui_navegar", resultado: resultadoPendiente), finVacio], abierto: false),
            (eventos: [.texto("Voy")], abierto: true),
        ])
        let almacen = await almacenOmpDeTurnos(transporte)
        almacen.texto = "Abre Motores"
        await almacen.enviar()
        let tarjeta = almacen.confirmaciones.first
        #expect(tarjeta != nil)
        almacen.texto = "Otra vez"
        let turno = Task { await almacen.enviar() }
        await esperarA { almacen.estado == .enviando }
        await almacen.detener()
        transporte.continuacion?.finish()
        await turno.value
        #expect(almacen.confirmaciones.isEmpty)
        if let tarjeta { await almacen.decidirConfirmacion(tarjeta, aprobada: true) }
        #expect(almacen.errorConfirmacion == "Esa acción ya no está pendiente.")
        #expect(almacen.estado == .detenido)
    }

    @Test("el estado denegado de omp solo aparece si la última llamada del turno se denegó")
    func denegadoOmpSoloSiLaUltima() async {
        let almacen = await almacenOmpDeTurnos(TransporteSecuencia([
            (eventos: [llamadaPendienteOmp, .resultadoHerramienta(nombre: "mcp__brida_ui_navegar", resultado: resultadoDenegado),
                       .llamadaHerramienta(nombre: "mcp__brida_estado", argumentos: "{}"),
                       .resultadoHerramienta(nombre: "mcp__brida_estado", resultado: resultadoEjecutado), finVacio], abierto: false),
        ]))
        almacen.texto = "Mira Motores y el estado"
        await almacen.enviar()
        #expect(almacen.estado == .listo)
    }
}

/// Transporte que además es el servicio: permite probar que releer el servicio no borra un turno cancelado.
nonisolated private final class TransporteConServicioCancelacion: TransporteChat, ServicioModeloVLM, @unchecked Sendable {
    private(set) var continuacion: AsyncThrowingStream<EventoChatVLM, Error>.Continuation?
    private let estadoJSON = #"{"version_contrato":1,"estado":"activo","modelo":"vlm-1","url":"http://127.0.0.1:8080/v1/chat","cabecera_token":"X-Gestor-Token","token":"t","guarda_contenido":false,"modelos":[]}"#

    func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
        AsyncThrowingStream { continuacion in self.continuacion = continuacion }
    }

    func detener() async {}

    func estadoServicio() async throws -> EstadoServicioVLM {
        try JSONDecoder().decode(EstadoServicioVLM.self, from: Data(estadoJSON.utf8))
    }

    func iniciarServicio(modelo: String) async throws -> EstadoServicioVLM { try await estadoServicio() }
    func pararServicio() async throws -> EstadoServicioVLM { try await estadoServicio() }
}

@Test("releer el servicio no borra el estado «cancelado» del turno", .estadoDePruebaPropio)
@MainActor
func releerElServicioNoBorraElCancelado() async {
    let transporte = TransporteConServicioCancelacion()
    let almacen = AlmacenChatVLM(transporte: transporte, repositorio: RepositorioTurnosMemoria())
    almacen.modelo = "vlm-1"
    almacen.texto = "Hola"
    let envio = Task { await almacen.enviar() }
    await esperarA { almacen.estado == .enviando || almacen.estado == .iniciando }
    await almacen.detener()
    transporte.continuacion?.finish()
    await envio.value
    #expect(almacen.estado == .detenido)
    await almacen.actualizarServicio()
    #expect(almacen.estado == .detenido)
}
