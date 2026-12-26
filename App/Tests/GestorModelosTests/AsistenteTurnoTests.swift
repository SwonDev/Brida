//
//  AsistenteTurnoTests — una respuesta que se corta, falla o se deja atrás no pierde lo que ya hizo ni toca otra conversación
//

import Foundation
@testable import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Asistente · lo que pasa con un turno a medias", .estadoDePruebaPropio, .serialized)
@MainActor
struct AsistenteTurnoTests {
    private static let borro: [EventoChatVLM] = [
        .llamadaHerramienta(nombre: "mcp__brida_modelo_borrar", argumentos: "{}"),
        .resultadoHerramienta(nombre: "mcp__brida_modelo_borrar", resultado: #"{"estado":"ejecutada"}"#)]
    private static let hecho = [PasoAsistente(herramienta: "modelo_borrar", estado: .hecho)]

    private struct Caso {
        let almacen: AlmacenChatVLM
        let muestra: ChatDeMuestra
        var pasos: [PasoAsistente]? { almacen.conversacionActiva?.mensajes.last?.pasos?.pasos }
        var guardadas: [String: ConversacionVLM] {
            Dictionary(almacen.conversaciones.map { ($0.mensajes.first?.texto ?? "", $0) }, uniquingKeysWith: { uno, _ in uno })
        }
    }

    private func caso(_ eventos: [EventoChatVLM], abierto: Bool = false, confirmador: ConfirmadorAccionAsistente? = nil) async -> Caso {
        let muestra = ChatDeMuestra(eventos: eventos, abierto: abierto)
        let almacen = AlmacenChatVLM(transporte: muestra, repositorio: AsistenteSinModeloPorDefectoTests.RepositorioMemoria(),
                                     harnessesAptos: [.omp], modoDeSerie: { .omp }, confirmador: confirmador, transporteHarness: muestra,
                                     modelosHarness: [ChatDeMuestra.modelo], pararControlMac: {}, centro: NotificationCenter())
        await almacen.cargar()
        almacen.modelo = ChatDeMuestra.modelo
        return Caso(almacen: almacen, muestra: muestra)
    }

    /// Envía y espera a que la respuesta esté a medias, con sus eventos ya leídos.
    private func aMedias(_ caso: Caso, _ texto: String) async -> Task<Void, Never> {
        caso.almacen.texto = texto
        let envio = Task { await caso.almacen.enviar() }
        #expect(await esperarConPlazo { !caso.almacen.respuestaEnCurso.isEmpty })
        return envio
    }

    @Test("Detener conserva lo que el Asistente ya había hecho")
    func detener() async {
        let caso = await caso(Self.borro + [.texto("Voy")], abierto: true)
        let envio = await aMedias(caso, "Borra ese modelo")
        await caso.almacen.detener()
        await envio.value
        #expect(caso.almacen.estado == .detenido && caso.pasos == Self.hecho)
    }

    @Test("Si el modelo no dice nada, lo que hizo se ve igual")
    func sinPalabras() async {
        let caso = await caso(Self.borro + [ChatDeMuestra.fin])
        caso.almacen.texto = "Borra ese modelo"
        await caso.almacen.enviar()
        #expect(caso.pasos == Self.hecho)
    }

    @Test("Un fallo a mitad deja en la conversación lo que ya cambió; si solo se había mirado, deja reintentar")
    func falloAMitad() async {
        let conCambio = await caso(Self.borro + [.error("Se cortó")])
        conCambio.almacen.texto = "Borra ese modelo"
        await conCambio.almacen.enviar()
        #expect(conCambio.pasos == Self.hecho)
        guard case .error = conCambio.almacen.estado else { Issue.record("no dice que falló"); return }

        let soloMiro = await caso([.llamadaHerramienta(nombre: "mcp__brida_disco_ver", argumentos: "{}"),
                                   .resultadoHerramienta(nombre: "mcp__brida_disco_ver", resultado: #"{"estado":"ejecutada"}"#), .error("Se cortó")])
        soloMiro.almacen.texto = "¿Cuánto queda?"
        await soloMiro.almacen.enviar()
        #expect(soloMiro.almacen.conversacionActiva?.mensajes.last?.rol == .usuario)
    }

    @Test("Abrir otra conversación a mitad de una respuesta la corta, la guarda en la suya y no mezcla las dos")
    func cambiarAMitad() async throws {
        let caso = await caso(Self.borro + [.texto("Voy")], abierto: true)
        let envio = await aMedias(caso, "Borra ese modelo")
        let primera = try #require(caso.almacen.conversacionActivaID)
        caso.almacen.nuevaConversacion()
        #expect(caso.almacen.estado == .listo && !caso.almacen.ocupado && caso.almacen.respuestaEnCurso.isEmpty)
        caso.almacen.texto = "Lo siguiente"
        caso.muestra.terminar([.texto(" y esto llega tarde"), ChatDeMuestra.fin])
        await envio.value
        #expect(caso.almacen.conversacionActivaID == nil && caso.almacen.texto == "Lo siguiente" && caso.almacen.respuestaEnCurso.isEmpty)
        #expect(caso.almacen.estado == .listo)
        let ultimo = try #require(caso.almacen.conversaciones.first { $0.id == primera }?.mensajes.last)
        #expect(ultimo.texto == "Voy" && ultimo.detenido && ultimo.pasos?.pasos == Self.hecho)
    }

    @Test("Lo que ya había llegado de la respuesta que se deja no sale en la conversación nueva")
    func loQueYaHabiaLlegado() async {
        let caso = await caso([.texto("Voy")], abierto: true)
        let envio = await aMedias(caso, "Hola")
        caso.muestra.terminar([.texto(" tarde"), ChatDeMuestra.fin])
        caso.almacen.nuevaConversacion()
        await envio.value
        #expect(caso.almacen.respuestaEnCurso.isEmpty && caso.almacen.conversacionActivaID == nil && caso.almacen.estado == .listo)
    }

    @Test("Dejar una respuesta no corta la de la conversación siguiente, aunque parar el Mac tarde")
    func laSiguienteNoSeCorta() async {
        let puerta = AsyncStream<Void>.makeStream()
        let muestra = ChatDeMuestra(eventos: [.texto("Voy")], abierto: true)
        let almacen = AlmacenChatVLM(transporte: muestra, repositorio: AsistenteSinModeloPorDefectoTests.RepositorioMemoria(),
                                     pararControlMac: { for await _ in puerta.stream {} }, centro: NotificationCenter())
        await almacen.cargar()
        almacen.modelo = ChatDeMuestra.modelo
        let primera = await aMedias(Caso(almacen: almacen, muestra: muestra), "Uno")
        almacen.nuevaConversacion()
        await primera.value
        let segunda = await aMedias(Caso(almacen: almacen, muestra: muestra), "Dos")
        puerta.continuation.finish()
        for _ in 0..<20 { await Task.yield() }
        muestra.terminar([.texto(" bien"), ChatDeMuestra.fin])
        await segunda.value
        #expect(almacen.conversacionActiva?.mensajes.map(\.texto) == ["Dos", "Voy bien"] && almacen.estado == .listo)
    }

    @Test("Volver a abrir la que se está contestando no la corta")
    func abrirLaMisma() async throws {
        let caso = await caso([.texto("Voy")], abierto: true)
        let envio = await aMedias(caso, "Hola")
        caso.almacen.abrir(try #require(caso.almacen.conversacionActivaID))
        #expect(caso.almacen.ocupado)
        caso.muestra.terminar([.texto(" bien"), ChatDeMuestra.fin])
        await envio.value
        #expect(caso.almacen.conversacionActiva?.mensajes.last?.texto == "Voy bien")
    }

    @Test("Borrar la conversación que se está contestando no la hace volver")
    func borrarAMitad() async {
        let caso = await caso([.texto("Voy")], abierto: true)
        let envio = await aMedias(caso, "Hola")
        caso.almacen.conversacionParaBorrar = caso.almacen.conversacionActivaID
        caso.almacen.borrarConfirmado()
        caso.muestra.terminar([ChatDeMuestra.fin])
        await envio.value
        #expect(caso.almacen.conversaciones.isEmpty && !caso.almacen.ocupado)
    }

    @Test("El nombre que se le pone mientras contesta se queda")
    func renombrarAMitad() async throws {
        let caso = await caso([.texto("Voy")], abierto: true)
        let envio = await aMedias(caso, "Hola")
        caso.almacen.pedirRenombrado(try #require(caso.almacen.conversacionActivaID))
        caso.almacen.tituloEdicion = "La del viaje"
        caso.almacen.renombrarConfirmado()
        caso.muestra.terminar([ChatDeMuestra.fin])
        await envio.value
        #expect(caso.almacen.conversacionActiva?.titulo == "La del viaje")
        #expect(caso.almacen.conversacionActiva?.mensajes.last?.texto == "Voy")
    }

    @Test("Lo que se escribe mientras el envío espera al servidor se queda en el cuadro")
    func escribirMientrasEspera() async {
        let servidor = ServidorQueTarda()
        let muestra = ChatDeMuestra()
        let almacen = AlmacenChatVLM(transporte: muestra, repositorio: AsistenteSinModeloPorDefectoTests.RepositorioMemoria(),
                                     harnessesAptos: [.omp], modoDeSerie: { .omp }, endpointOpenAIOmp: "http://127.0.0.1:9/v1",
                                     servidorDeModelos: .init(modelos: { _ in servidor.preguntar() }, gracia: .milliseconds(200),
                                                              pausa: .milliseconds(10)), pararControlMac: {}, centro: NotificationCenter())
        await almacen.cargar()
        almacen.modelo = ChatDeMuestra.modelo
        almacen.texto = "Hola"
        let envio = Task { await almacen.enviar() }
        #expect(await esperarConPlazo { almacen.esperandoHerramientas })
        almacen.texto = "Hola, y otra cosa"
        await envio.value
        #expect(almacen.conversacionActiva?.mensajes.first?.texto == "Hola" && almacen.texto == ", y otra cosa")
    }

    @Test("Pulsar Permitir y No permitir seguidos registra una sola decisión")
    func unaDecision() async throws {
        let casa = FileManager.default.temporaryDirectory.appendingPathComponent("decide-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: casa, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: casa) }
        let python = casa.path + "/python3"
        try Data("#!/bin/sh\nprintf '%s ' \"$@\" >> \"$0.args\"\ncat > /dev/null\n".utf8).write(to: URL(fileURLWithPath: python))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: python)
        let confirmador = ConfirmadorAccionAsistente(
            firmante: FirmanteDecisionEd25519(almacen: AlmacenClaveFirmaBridaTemporal()),
            servidor: ServidorMCPBrida(python: python, carpetaPaquete: casa.path, entorno: ["PATH": "/usr/bin:/bin"]))
        let pide = #"{"estado":"pendiente_confirmacion","confirmacion":{"id":"abcdefghijklmnop","impacto":"Borra","nivel":"destructiva","#
            + #""herramienta":"modelo_borrar","huella":"\#(String(repeating: "a", count: 64))","expira_ms":1800000000000}}"#
        let caso = await caso([.llamadaHerramienta(nombre: "mcp__brida_modelo_borrar", argumentos: "{}"),
                               .resultadoHerramienta(nombre: "mcp__brida_modelo_borrar", resultado: pide), .texto("Falta tu permiso."),
                               ChatDeMuestra.fin], confirmador: confirmador)
        caso.almacen.texto = "Borra ese modelo"
        await caso.almacen.enviar()
        let tarjeta = try #require(caso.almacen.confirmaciones.first)
        async let niega: Void = caso.almacen.decidirConfirmacion(tarjeta, aprobada: false)
        async let permite: Void = caso.almacen.decidirConfirmacion(tarjeta, aprobada: true)
        _ = await (niega, permite)
        let ordenes = try String(contentsOfFile: python + ".args", encoding: .utf8)
        #expect(ordenes.components(separatedBy: "confirmar abcdefghijklmnop").count == 2, "\(ordenes)")
        #expect(caso.almacen.errorConfirmacion == nil && !caso.almacen.decidiendo.enVuelo(tarjeta.id))
    }
}
