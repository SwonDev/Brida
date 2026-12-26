//
//  AsistenteStreamingTests.swift — regresión del streaming SSE del Asistente
//
//  Cubre el transporte HTTP (deltas, evento final, error y compatibilidad JSON)
//  y el almacén (burbuja progresiva, primer token, detener y guardar lo escrito).
//

import Foundation
import GestorModelosCore
import Synchronization
import Testing
@testable import GestorModelos

nonisolated private final class ProtocoloSSEFalso: URLProtocol, @unchecked Sendable {
    static let cuerpo = Mutex<Data?>(nil)
    nonisolated(unsafe) static var eventos = ""
    nonisolated(unsafe) static var tipoContenido = "text/event-stream; charset=utf-8"
    nonisolated(unsafe) static var estado = 200

    static func reiniciar() {
        cuerpo.withLock { $0 = nil }
        eventos = ""
        tipoContenido = "text/event-stream; charset=utf-8"
        estado = 200
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.cuerpo.withLock { $0 = Self.leerCuerpo(request) }
        guard let url = request.url,
              let respuesta = HTTPURLResponse(url: url, statusCode: Self.estado, httpVersion: "HTTP/1.1",
                                              headerFields: ["Content-Type": Self.tipoContenido]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: respuesta, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.eventos.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func leerCuerpo(_ request: URLRequest) -> Data? {
        if let cuerpo = request.httpBody { return cuerpo }
        guard let flujo = request.httpBodyStream else { return nil }
        flujo.open(); defer { flujo.close() }
        var datos = Data(); var buffer = [UInt8](repeating: 0, count: 4096)
        while flujo.hasBytesAvailable {
            let n = flujo.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            datos.append(buffer, count: n)
        }
        return datos
    }
}

private final class ClienteFlujoFalso: TransporteChat, ServicioModeloVLM, @unchecked Sendable {
    private var estado: EstadoServicioVLM
    private(set) var inicios = 0
    private(set) var cancelado = false
    var modoEspera = false

    init() throws {
        let datos = Data(#"{"version_contrato":1,"estado":"parado","modelos":[{"id":"qwen3.5-0.8b","nombre":"Qwen 3.5 0.8B","pico_gib":2.4}],"defecto":"qwen3.5-0.8b","guarda_contenido":false}"#.utf8)
        estado = try JSONDecoder().decode(EstadoServicioVLM.self, from: datos)
    }

    func estadoServicio() async throws -> EstadoServicioVLM { estado }

    func iniciarServicio(modelo: String) async throws -> EstadoServicioVLM {
        inicios += 1
        let texto = """
        {"version_contrato":1,"estado":"activo","url":"http://127.0.0.1:8765/v1/chat","cabecera_token":"X-Gestor-Token","token":"efimero","modelo":"\(modelo)","modelos":[{"id":"qwen3.5-0.8b","nombre":"Qwen 3.5 0.8B","pico_gib":2.4}],"defecto":"qwen3.5-0.8b","guarda_contenido":false}
        """
        let datos = Data(texto.utf8)
        estado = try JSONDecoder().decode(EstadoServicioVLM.self, from: datos)
        return estado
    }

    func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
        AsyncThrowingStream { continuacion in
            let trabajo = Task {
                do {
                    if self.modoEspera {
                        continuacion.yield(.texto("Parte escrita "))
                        _ = await esperarConPlazo(cada: .milliseconds(10), plazo: .seconds(120)) { self.cancelado }
                        if self.cancelado { throw CancellationError() }
                    }
                    continuacion.yield(.texto("Azul "))
                    continuacion.yield(.texto("marino."))
                    continuacion.yield(.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: nil)))
                    continuacion.finish()
                } catch {
                    continuacion.finish(throwing: error)
                }
            }
            continuacion.onTermination = { _ in trabajo.cancel() }
        }
    }

    func detener() async { cancelado = true }
    func pararServicio() async throws -> EstadoServicioVLM { estado }
}

private func recoger(_ flujo: AsyncThrowingStream<EventoChatVLM, Error>) async throws -> [EventoChatVLM] {
    var eventos: [EventoChatVLM] = []
    for try await evento in flujo { eventos.append(evento) }
    return eventos
}

@Suite("Streaming del Asistente", .serialized, .estadoDePruebaPropio)
struct AsistenteStreamingTests {
    private func carpeta(_ prefijo: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("\(prefijo)-\(UUID().uuidString)", isDirectory: true)
    }

    private func estadoActivo() throws -> EstadoServicioVLM {
        try JSONDecoder().decode(EstadoServicioVLM.self, from: Data(
            #"{"version_contrato":1,"estado":"activo","url":"http://127.0.0.1:8765/v1/chat","cabecera_token":"X-Gestor-Token","token":"efimero","modelo":"inkling-2-mini","guarda_contenido":false}"#.utf8))
    }

    @Test("El transporte pide stream, entrega deltas y cierra con la respuesta final")
    func clienteSSE() async throws {
        ProtocoloSSEFalso.reiniciar()
        ProtocoloSSEFalso.eventos = """
        event: inicio
        data: {"estado":"generando"}

        event: token
        data: {"canal":"respuesta","delta":"Azul "}

        event: token
        data: {"canal":"respuesta","delta":"marino."}

        event: final
        data: {"version_contrato":0,"estado":"ok","respuesta":"Azul marino.","razonamiento":null,"truncado":false,"guarda_contenido":false,"error":null}

        """
        let configuracion = URLSessionConfiguration.ephemeral
        configuracion.protocolClasses = [ProtocoloSSEFalso.self]
        let cliente = TransporteModeloDirectoVLM(sesion: URLSession(configuration: configuracion), estado: try estadoActivo())
        let solicitud = SolicitudChatVLM(
            mensajes: [MensajeSolicitudVLM(rol: .usuario, texto: "Di azul")],
            razonamiento: .off
        )
        let eventos = try await recoger(cliente.responder(solicitud))
        #expect(eventos == [
            .texto("Azul "),
            .texto("marino."),
            .fin(FinRespuestaChatVLM(texto: "Azul marino.", razonamiento: nil, truncado: false, modelo: nil)),
        ])
        let cuerpo = try #require(ProtocoloSSEFalso.cuerpo.withLock { $0 })
        let objeto = try #require(JSONSerialization.jsonObject(with: cuerpo) as? [String: Any])
        #expect(objeto["stream"] as? Bool == true)
        #expect(objeto["version_contrato"] == nil)
    }

    @Test("Un flujo que supera el tope se corta como cuerpo demasiado grande")
    func flujoSuperaTope() async throws {
        ProtocoloSSEFalso.reiniciar()
        ProtocoloSSEFalso.eventos = String(repeating: "x", count: 256)
        let configuracion = URLSessionConfiguration.ephemeral
        configuracion.protocolClasses = [ProtocoloSSEFalso.self]
        let cliente = TransporteModeloDirectoVLM(sesion: URLSession(configuration: configuracion), topeFlujo: 64,
                                                 estado: try estadoActivo())
        do {
            _ = try await recoger(cliente.responder(
                SolicitudChatVLM(mensajes: [MensajeSolicitudVLM(rol: .usuario, texto: "hola")], razonamiento: .off)
            ))
            Issue.record("El flujo por encima del tope debía cortarse")
        } catch let error as ErrorChatVLM {
            #expect(error == .cuerpoDemasiadoGrande)
        }
    }

    @Test("Un backend anterior sin SSE se acepta como respuesta completa")
    func compatibilidadJSON() async throws {
        ProtocoloSSEFalso.reiniciar()
        ProtocoloSSEFalso.tipoContenido = "application/json"
        ProtocoloSSEFalso.eventos = #"{"respuesta":"Sin streaming","guarda_contenido":false,"error":null}"#
        let configuracion = URLSessionConfiguration.ephemeral
        configuracion.protocolClasses = [ProtocoloSSEFalso.self]
        let cliente = TransporteModeloDirectoVLM(sesion: URLSession(configuration: configuracion), estado: try estadoActivo())
        let eventos = try await recoger(cliente.responder(
            SolicitudChatVLM(mensajes: [MensajeSolicitudVLM(rol: .usuario, texto: "hola")], razonamiento: .off)
        ))
        #expect(eventos == [.fin(FinRespuestaChatVLM(texto: "Sin streaming", razonamiento: nil, truncado: false, modelo: nil))])
    }

    @Test("El evento error del backend se convierte en estado visible")
    func errorSSE() async throws {
        ProtocoloSSEFalso.reiniciar()
        ProtocoloSSEFalso.eventos = """
        event: error
        data: {"codigo":"ocupado","mensaje":"hay otra respuesta en curso"}

        """
        let configuracion = URLSessionConfiguration.ephemeral
        configuracion.protocolClasses = [ProtocoloSSEFalso.self]
        let cliente = TransporteModeloDirectoVLM(sesion: URLSession(configuration: configuracion), estado: try estadoActivo())
        do {
            _ = try await recoger(cliente.responder(
                SolicitudChatVLM(mensajes: [MensajeSolicitudVLM(rol: .usuario, texto: "hola")], razonamiento: .off)
            ))
            Issue.record("El error SSE debía lanzar")
        } catch let error as ErrorChatVLM {
            #expect(error == .ocupado)
        }
    }

    @MainActor
    @Test("La burbuja crece con cada delta, la respuesta final se guarda una vez y lleva su primer token")
    func progresoYGuardado() async throws {
        let raiz = carpeta("qa-stream-store")
        defer { try? FileManager.default.removeItem(at: raiz) }
        let cliente = try ClienteFlujoFalso()
        let chat = AlmacenChatVLM(transporte: cliente,
                                  repositorio: DirectorioConversacionesVLM(directorio: raiz))
        await chat.cargar()
        chat.modelo = "qwen3.5-0.8b"
        chat.texto = "Di azul"
        // Con el servicio parado, enviar() autocarga y completa el turno.
        await chat.enviar()
        #expect(chat.conversacionActiva?.mensajes.count == 2)
        #expect(chat.conversacionActiva?.mensajes.last?.texto == "Azul marino.")
        #expect(chat.conversacionActiva?.mensajes.last?.metricas?.primerTokenS != nil)
        #expect(!chat.streaming)
        let reabierta = AlmacenChatVLM(transporte: cliente,
                                       repositorio: DirectorioConversacionesVLM(directorio: raiz))
        await reabierta.cargar()
        #expect(reabierta.conversacionActiva == nil)
        #expect(try DirectorioConversacionesVLM(directorio: raiz).cargar().first?.mensajes.count == 2)
    }

    @MainActor
    @Test("Detener conserva lo escrito y deja el estado detenido")
    func detenerConservaParcial() async throws {
        let raiz = carpeta("qa-stream-detener")
        defer { try? FileManager.default.removeItem(at: raiz) }
        let cliente = try ClienteFlujoFalso()
        cliente.modoEspera = true
        let chat = AlmacenChatVLM(transporte: cliente,
                                  repositorio: DirectorioConversacionesVLM(directorio: raiz))
        await chat.cargar()
        chat.modelo = "qwen3.5-0.8b"
        chat.texto = "Escribe largo"
        // enviar() posee el turno entero (autocarga + respuesta); se lanza en una tarea para
        // poder detenerlo mientras escribe.
        let tareaEnvio = Task { await chat.enviar() }
        _ = await esperarConPlazo(cada: .milliseconds(10)) { !chat.respuestaEnCurso.isEmpty }
        #expect(chat.respuestaEnCurso == "Parte escrita ")
        await chat.detener()
        await tareaEnvio.value
        #expect(cliente.cancelado)
        #expect(chat.estado == .detenido)
        #expect(!chat.streaming)
        #expect(chat.conversacionActiva?.mensajes.last?.texto == "Parte escrita")
        #expect(chat.conversacionActiva?.mensajes.last?.detenido == true)
        #expect(chat.conversacionActiva?.mensajes.last?.truncado == false)
    }
}
