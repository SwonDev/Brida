//
//  ChatVLMTests.swift — URL de loopback, historial y servicio simulado
//

import Foundation
import GestorModelosCore
import Synchronization
import Testing
@testable import GestorModelos

nonisolated private final class ProtocoloChatVLMFalso: URLProtocol, @unchecked Sendable {
    static let recibida = Mutex<URLRequest?>(nil)
    static let cuerpoPeticion = Mutex<Data?>(nil)
    static let cuerpoRespuesta = Mutex(
        Data(#"{"respuesta":"Correcto","razonamiento":null,"truncado":false,"metricas":{"tokens":1},"guarda_contenido":false,"error":null}"#.utf8)
    )

    static func reiniciar() {
        recibida.withLock { $0 = nil }
        cuerpoPeticion.withLock { $0 = nil }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.recibida.withLock { $0 = request }
        Self.cuerpoPeticion.withLock { $0 = Self.leerCuerpo(request) }
        guard let url = request.url,
              let respuesta = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                              headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: respuesta, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.cuerpoRespuesta.withLock { $0 })
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func leerCuerpo(_ request: URLRequest) -> Data? {
        if let cuerpo = request.httpBody { return cuerpo }
        guard let flujo = request.httpBodyStream else { return nil }
        flujo.open()
        defer { flujo.close() }
        var datos = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while flujo.hasBytesAvailable {
            let leidos = flujo.read(&buffer, maxLength: buffer.count)
            if leidos < 0 { return nil }
            if leidos == 0 { break }
            datos.append(buffer, count: leidos)
        }
        return datos
    }
}

@MainActor
@Suite("Chat VLM e historial local", .estadoDePruebaPropio)
struct ChatVLMTests {
    @Test("El endpoint HTTP solo acepta loopback, puerto y ruta exactos")
    func validadorLoopbackHTTP() {
        for valor in [
            "http://127.0.0.1:8765/v1/chat",
            "http://localhost:8080/v1/chat",
            "http://[::1]:9000/v1/chat",
        ] {
            #expect(EstadoServicioVLM.urlLoopbackHTTP(valor) != nil, "Debe admitir \(valor)")
        }
        for valor in [
            "https://127.0.0.1:8765/v1/chat",
            "http://example.com:8765/v1/chat",
            "http://127.0.0.1/v1/chat",
            "http://127.0.0.1:8765/v1/chat/",
            "http://127.0.0.1:8765/v1/chat?redir=https://example.com",
            "http://usuario@127.0.0.1:8765/v1/chat",
            "http://127.0.0.1:0/v1/chat",
            "http://127.0.0.1:65536/v1/chat",
            "file:///v1/chat",
            "http://127.0.0.2:8765/v1/chat",
        ] {
            #expect(EstadoServicioVLM.urlLoopbackHTTP(valor) == nil, "Debe rechazar \(valor)")
        }
        #expect(EstadoServicioVLM.urlLoopbackHTTP(nil) == nil)
    }

    @Test("El contrato activo exige token efímero y guarda_contenido false")
    func estadoSeguro() throws {
        let seguro = try estadoJSON(estado: "activo", modelo: "inkling-2-mini")
        #expect(seguro.activoYSeguro)
        let inseguro = try estadoJSON(estado: "activo", modelo: "inkling-2-mini", guarda: true)
        #expect(!inseguro.activoYSeguro)
        let remoto = try JSONDecoder().decode(EstadoServicioVLM.self, from: Data(#"{"version_contrato":1,"estado":"activo","url":"http://example.com:8765/v1/chat","cabecera_token":"X-Gestor-Token","token":"efimero","modelo":"inkling-2-mini","modelos":[],"defecto":"inkling-2-mini","guarda_contenido":false}"#.utf8))
        #expect(!remoto.activoYSeguro)
    }

    @Test("El cuerpo HTTP del chat con visión no incluye la versión reservada al verbo CLI")
    func cuerpoHTTPDelServicio() async throws {
        ProtocoloChatVLMFalso.reiniciar()
        let endpoint = try #require(URL(string: "http://127.0.0.1:8765/v1/chat"))
        let configuracion = URLSessionConfiguration.ephemeral
        configuracion.protocolClasses = [ProtocoloChatVLMFalso.self]
        let estado = try estadoJSON(estado: "activo", modelo: "inkling-2-mini")
        let cliente = TransporteModeloDirectoVLM(sesion: URLSession(configuration: configuracion), estado: estado)
        let imagen = "data:image/png;base64,AA=="
        let solicitud = SolicitudChatVLM(
            mensajes: [MensajeSolicitudVLM(
                rol: .usuario, texto: "¿Qué aparece?", imagenes: [imagen]
            )],
            razonamiento: .off
        )

        var eventos: [EventoChatVLM] = []
        for try await evento in cliente.responder(solicitud) { eventos.append(evento) }
        let cierre = eventos.compactMap { evento -> FinRespuestaChatVLM? in
            guard case let .fin(fin) = evento else { return nil }
            return fin
        }.first
        #expect(cierre?.texto == "Correcto")
        let peticion = try #require(ProtocoloChatVLMFalso.recibida.withLock { $0 })
        #expect(peticion.url == endpoint)
        let datos = try #require(ProtocoloChatVLMFalso.cuerpoPeticion.withLock { $0 })
        let objeto = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
        // El ejecutor recibe los campos del perfil aplanados. Sin perfil
        // activo, sistema y plantilla viajan vacíos y el resto se omite.
        #expect(Set(objeto.keys) == Set(["mensajes", "max_tokens", "razonamiento",
                                         "temperatura", "sistema", "plantilla", "stream"]))
        #expect(objeto["version_contrato"] == nil)
        let mensajes = try #require(objeto["mensajes"] as? [[String: Any]])
        #expect(mensajes.first?["imagenes"] as? [String] == [imagen])
    }

    @Test("Una conversación versionada vuelve a cargar referencias y no bytes")
    func persistenciaJSONVersionada() throws {
        let raiz = carpetaTemporal("chat-json")
        defer { try? FileManager.default.removeItem(at: raiz) }
        let repo = DirectorioConversacionesVLM(directorio: raiz)
        let ruta = "/volumen-simulado/AI/generaciones/imagen/muestra.png"
        let referencia = ReferenciaImagenConversacionVLM(ruta: ruta, nombre: "muestra.png", mime: "image/png")
        let instante = Date(timeIntervalSince1970: 1_800_000_000)
        var conversacion = ConversacionVLM(titulo: "Cerámica", creada: instante, actualizada: instante,
                                           modelo: "inkling-2-mini", razonamiento: .medium)
        conversacion.mensajes = [
            MensajeConversacionVLM(rol: .usuario, texto: "¿Qué ves?", creado: instante, imagenes: [referencia]),
            MensajeConversacionVLM(rol: .modelo, texto: "Una pieza azul.", creado: instante),
        ]
        try repo.guardar(conversacion)
        let leidas = try repo.cargar()
        #expect(leidas == [conversacion])
        #expect(leidas.first?.mensajes.first?.imagenes.first?.ruta == ruta)
        let json = try String(contentsOf: raiz.appendingPathComponent("\(conversacion.id.uuidString.lowercased()).json"), encoding: .utf8)
        #expect(json.contains("\"version\":1"))
        #expect(json.contains(ruta.replacingOccurrences(of: "/", with: "\\/")))
        #expect(!json.contains("base64"))
        let modo = try FileManager.default.attributesOfItem(atPath: raiz.appendingPathComponent("\(conversacion.id.uuidString.lowercased()).json").path)[.posixPermissions] as? NSNumber
        #expect(modo?.intValue == 0o600)
    }

    @Test("El cliente simulado envía, guarda, reabre y continúa sin copiar imágenes")
    func idaVueltaConClienteSimulado() async throws {
        let raiz = carpetaTemporal("chat-ida-vuelta")
        defer { try? FileManager.default.removeItem(at: raiz) }
        let repo = DirectorioConversacionesVLM(directorio: raiz)
        let cliente = try ClienteChatVLMFalso()
        let chat = AlmacenChatVLM(transporte: cliente, repositorio: repo)
        await chat.cargar()
        #expect(chat.conversaciones.isEmpty)
        #expect(cliente.conteoInicios() == 0)

        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        let rutaImagen = raiz.appendingPathComponent("pieza.png")
        try pngMinimo.write(to: rutaImagen)
        let imagen = ReferenciaImagenConversacionVLM(ruta: rutaImagen.path, nombre: rutaImagen.lastPathComponent,
                                                     mime: "image/png")
        chat.modelo = "inkling-2-mini"
        chat.razonamiento = .medium
        chat.agregarAdjuntos([imagen])
        chat.texto = "Describe la pieza azul"
        // Con el servicio parado, enviar() autocarga el modelo y completa el turno entero;
        // ya no hay confirmación previa que resolver.
        await chat.enviar()

        let primera = try #require(chat.conversacionActiva)
        #expect(primera.titulo == "Describe la pieza azul")
        #expect(primera.mensajes.count == 2)
        #expect(primera.mensajes[0].imagenes == [imagen])
        #expect(primera.mensajes[1].texto == "Se ve una pieza de cerámica azul.")
        #expect(cliente.conteoInicios() == 1)
        let peticionInicial = try #require(cliente.ultimaSolicitud())
        #expect(peticionInicial.mensajes.count == 1)
        #expect(peticionInicial.mensajes[0].imagenes.first?.hasPrefix("data:image/png;base64,") == true)
        let jsonEnDisco = try String(contentsOf: raiz.appendingPathComponent("\(primera.id.uuidString.lowercased()).json"), encoding: .utf8)
        #expect(jsonEnDisco.contains(rutaImagen.path.replacingOccurrences(of: "/", with: "\\/")))
        #expect(!jsonEnDisco.contains("data:image/png;base64"))

        let reabierto = AlmacenChatVLM(transporte: cliente, repositorio: repo)
        await reabierto.cargar()
        reabierto.abrir(primera.id)
        let restaurada = try #require(reabierto.conversacionActiva)
        #expect(restaurada.id == primera.id)
        #expect(restaurada.titulo == primera.titulo)
        #expect(restaurada.mensajes.map(\.id) == primera.mensajes.map(\.id))
        #expect(abs(restaurada.actualizada.timeIntervalSince(primera.actualizada)) < 0.00001)
        reabierto.texto = "¿Y su textura?"
        // El servicio ya sirve el modelo (carga del primer turno): envío directo, sin confirmación.
        await reabierto.enviar()
        let continuada = try #require(reabierto.conversacionActiva)
        #expect(continuada.id == primera.id)
        #expect(continuada.mensajes.count == 4)
        #expect(cliente.conteoInicios() == 1)
        let segundaSolicitud = try #require(cliente.ultimaSolicitud())
        #expect(segundaSolicitud.mensajes.count == 3)
        #expect(segundaSolicitud.mensajes[0].texto == "Describe la pieza azul")
        #expect(segundaSolicitud.mensajes[2].texto == "¿Y su textura?")

        reabierto.pedirRenombrado(primera.id)
        reabierto.tituloEdicion = "Cerámica azul"
        reabierto.renombrarConfirmado()
        #expect(reabierto.conversacionActiva?.titulo == "Cerámica azul")
        reabierto.busquedaConversaciones = "cerámica"
        #expect(reabierto.conversacionesFiltradas.count == 1)
        reabierto.conversacionParaBorrar = primera.id
        reabierto.borrarConfirmado()
        #expect(reabierto.conversaciones.isEmpty)
        #expect(try repo.cargar().isEmpty)
        await reabierto.cerrarSesion()
        #expect(cliente.conteoParadas() == 1)
    }

    @Test("Un 409 conserva el turno local y permite reintentar")
    func ocupadoYReintento() async throws {
        let raiz = carpetaTemporal("chat-ocupado")
        defer { try? FileManager.default.removeItem(at: raiz) }
        let cliente = try ClienteChatVLMFalso()
        cliente.respuestaOcupada = true
        let chat = AlmacenChatVLM(transporte: cliente,
                                  repositorio: DirectorioConversacionesVLM(directorio: raiz))
        await chat.cargar()
        chat.modelo = "qwen3.5-0.8b"
        chat.texto = "¿Qué ves?"
        // enviar() autocarga y responde en el mismo turno; el 409 llega con el mensaje ya
        // registrado.
        await chat.enviar()
        #expect(chat.estado == .ocupado)
        #expect(chat.conversacionActiva?.mensajes.last?.rol == .usuario)
        cliente.respuestaOcupada = false
        await chat.reintentar()
        #expect(chat.estado == .listo)
        #expect(chat.conversacionActiva?.mensajes.last?.rol == .modelo)
    }

    @Test("El aplazamiento y el truncado llegan como estados visibles")
    func aplazadoYTruncado() async throws {
        let raizAplazado = carpetaTemporal("chat-aplazado")
        defer { try? FileManager.default.removeItem(at: raizAplazado) }
        let clienteAplazado = try ClienteChatVLMFalso()
        clienteAplazado.motivoAplazamiento = "Memoria reservada para otra generación."
        let chatAplazado = AlmacenChatVLM(transporte: clienteAplazado,
                                          repositorio: DirectorioConversacionesVLM(directorio: raizAplazado))
        await chatAplazado.cargar()
        chatAplazado.modelo = "qwen3.5-0.8b"
        chatAplazado.texto = "Describe la imagen"
        // La autocarga se aplaza; el mensaje queda registrado (nunca se pierde) y el
        // aplazamiento llega como estado visible.
        await chatAplazado.enviar()
        #expect(chatAplazado.estado == .aplazado("Memoria reservada para otra generación."))
        #expect(chatAplazado.conversacionActiva?.mensajes.last?.rol == .usuario)
        #expect(chatAplazado.texto.isEmpty)

        let raizTruncado = carpetaTemporal("chat-truncado")
        defer { try? FileManager.default.removeItem(at: raizTruncado) }
        let clienteTruncado = try ClienteChatVLMFalso()
        clienteTruncado.respuestaTruncada = true
        let chatTruncado = AlmacenChatVLM(transporte: clienteTruncado,
                                          repositorio: DirectorioConversacionesVLM(directorio: raizTruncado))
        await chatTruncado.cargar()
        chatTruncado.modelo = "qwen3.5-0.8b"
        chatTruncado.texto = "Resume la imagen"
        await chatTruncado.enviar()
        #expect(chatTruncado.estado == .truncado)
        #expect(chatTruncado.conversacionActiva?.mensajes.last?.truncado == true)
    }

    @Test("La captura simulada no consulta ni inicia el servicio")
    func capturaSinServicio() async throws {
        let cliente = try ClienteChatVLMFalso()
        let chat = AlmacenChatVLM(transporte: cliente,
                                  repositorio: DirectorioConversacionesVLM(directorio: carpetaTemporal("chat-captura")))
        chat.prepararCaptura(rutaImagen: nil, modelo: "qwen3.5-0.8b")
        await chat.cargar()
        #expect(chat.capturaSimulada)
        #expect(chat.conversacionActiva?.mensajes.count == 2)
        #expect(cliente.conteoEstados() == 0)
        #expect(cliente.conteoInicios() == 0)
    }

    @Test("Un servicio parado con defecto no elige modelo: lo elige el usuario")
    func defectoNoEligeModelo() async throws {
        let chat = AlmacenChatVLM(transporte: try ClienteChatVLMFalso(),
                                  repositorio: DirectorioConversacionesVLM(directorio: carpetaTemporal("chat-defecto")))
        await chat.actualizarServicio()
        #expect(chat.modelo == nil)
    }

    private func estadoJSON(estado: String, modelo: String, guarda: Bool = false) throws -> EstadoServicioVLM {
        let texto = """
        {"version_contrato":1,"estado":"\(estado)","url":"http://127.0.0.1:8765/v1/chat","cabecera_token":"X-Gestor-Token","token":"efimero","modelo":"\(modelo)","modelos":[],"defecto":"inkling-2-mini","guarda_contenido":\(guarda)}
        """
        return try JSONDecoder().decode(EstadoServicioVLM.self, from: Data(texto.utf8))
    }

    private func carpetaTemporal(_ prefijo: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("\(prefijo)-\(UUID().uuidString)", isDirectory: true)
    }

    private var pngMinimo: Data { Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x00]) }
}

private final class ClienteChatVLMFalso: TransporteChat, ServicioModeloVLM, @unchecked Sendable {
    private var estado: EstadoServicioVLM
    private var inicios = 0
    private var paradas = 0
    private var consultasEstado = 0
    private var solicitudes: [SolicitudChatVLM] = []
    var motivoAplazamiento: String?
    var respuestaOcupada = false
    var respuestaTruncada = false

    init() throws {
        let datos = Data(#"{"version_contrato":1,"estado":"parado","modelos":[{"id":"inkling-2-mini","nombre":"Inkling 2 Mini","pico_gib":18.2},{"id":"qwen3.5-0.8b","nombre":"Qwen 3.5 0.8B","pico_gib":2.4}],"defecto":"inkling-2-mini","guarda_contenido":false}"#.utf8)
        estado = try JSONDecoder().decode(EstadoServicioVLM.self, from: datos)
    }

    func estadoServicio() async throws -> EstadoServicioVLM {
        consultasEstado += 1
        return estado
    }

    func iniciarServicio(modelo: String) async throws -> EstadoServicioVLM {
        inicios += 1
        if let motivoAplazamiento {
            let json = """
            {"version_contrato":1,"estado":"aplazado","aplazado":{"motivo":"\(motivoAplazamiento)"},"guarda_contenido":false}
            """
            estado = try JSONDecoder().decode(EstadoServicioVLM.self, from: Data(json.utf8))
            return estado
        }
        let json = """
        {"version_contrato":1,"estado":"activo","url":"http://127.0.0.1:8765/v1/chat","cabecera_token":"X-Gestor-Token","token":"efimero","modelo":"\(modelo)","modelos":[{"id":"inkling-2-mini","nombre":"Inkling 2 Mini","pico_gib":18.2},{"id":"qwen3.5-0.8b","nombre":"Qwen 3.5 0.8B","pico_gib":2.4}],"defecto":"inkling-2-mini","guarda_contenido":false}
        """
        estado = try JSONDecoder().decode(EstadoServicioVLM.self, from: Data(json.utf8))
        return estado
    }

    func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
        solicitudes.append(solicitud)
        let ocupada = respuestaOcupada
        let truncada = respuestaTruncada
        return AsyncThrowingStream { continuacion in
            if ocupada {
                continuacion.finish(throwing: ErrorChatVLM.ocupado)
                return
            }
            continuacion.yield(.razonamiento("He observado el color y el contorno."))
            continuacion.yield(.texto("Se ve una pieza de cerámica azul."))
            continuacion.yield(.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: truncada, modelo: "inkling-2-mini")))
            continuacion.finish()
        }
    }

    func detener() async {}

    func pararServicio() async throws -> EstadoServicioVLM {
        paradas += 1
        let datos = Data(#"{"version_contrato":1,"estado":"parado","guarda_contenido":false}"#.utf8)
        estado = try JSONDecoder().decode(EstadoServicioVLM.self, from: datos)
        return estado
    }

    func conteoEstados() -> Int { consultasEstado }
    func conteoInicios() -> Int { inicios }
    func conteoParadas() -> Int { paradas }
    func ultimaSolicitud() -> SolicitudChatVLM? { solicitudes.last }
}
