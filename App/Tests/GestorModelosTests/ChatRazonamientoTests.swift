//
//  ChatRazonamientoTests.swift — pruebas de comportamiento para modelos razonadores en el chat
//
//  Cubre:
//  1. max_tokens suficiente (perfil o defecto generoso, nunca fijo bajo).
//  2. Streaming SSE con reasoning_content, finish_reason=length y métricas de razonamiento.
//  3. TTFT de razonamiento y TTFT de contenido etiquetados, más tokens de razonamiento.
//  4. Aviso de límite agotado razonando y acciones «Continuar» y «Subir el límite».
//

import Foundation
import GestorModelosCore
import Synchronization
import Testing
@testable import GestorModelos

nonisolated private final class ProtocoloRazonamientoFalso: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var eventos = ""
    nonisolated(unsafe) static var tipoContenido = "text/event-stream; charset=utf-8"

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
              let respuesta = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                              headerFields: ["Content-Type": Self.tipoContenido]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: respuesta, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.eventos.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class TransporteRazonamientoFalso: TransporteChat, @unchecked Sendable {
    let solicitudes = Mutex<[SolicitudChatVLM]>([])
    let guion: Mutex<[[EventoChatVLM]]>

    init(guion: [[EventoChatVLM]]) {
        self.guion = Mutex(guion)
    }

    func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
        solicitudes.withLock { $0.append(solicitud) }
        let eventos = guion.withLock { lista -> [EventoChatVLM] in
            guard !lista.isEmpty else { return [] }
            return lista.removeFirst()
        }
        return AsyncThrowingStream { continuacion in
            for evento in eventos {
                continuacion.yield(evento)
            }
            continuacion.finish()
        }
    }

    func detener() async {}
}

@Suite("Chat ante modelos que razonan", .serialized, .estadoDePruebaPropio)
struct ChatRazonamientoTests {
    // MARK: - Slice 1: max_tokens suficiente

    @Test("SolicitudChatVLM sin perfil usa un max_tokens generoso, nunca un valor fijo bajo")
    func solicitudSinPerfilUsaMaxTokensGeneroso() {
        let solicitud = SolicitudChatVLM(
            mensajes: [MensajeSolicitudVLM(rol: .usuario, texto: "Hola")],
            razonamiento: .medium
        )
        #expect(solicitud.maxTokens >= 2_048)
        #expect(solicitud.maxTokens == SolicitudChatVLM.maxTokensPorDefecto)

        let cuerpo = CuerpoSolicitudFlujoVLM(solicitud)
        #expect(cuerpo.maxTokens == SolicitudChatVLM.maxTokensPorDefecto)
    }

    @Test("SolicitudChatVLM con perfil usa el max_tokens del perfil")
    func solicitudConPerfilUsaMaxTokensDelPerfil() {
        let perfil = ParametrosChatPerfil(
            modelo: "inkling-2-mini",
            motor: "mlx",
            temperatura: 0.6,
            topP: 0.95,
            maxTokens: 8_192,
            sistema: "",
            plantilla: "",
            origenPlantilla: "motor",
            origen: "perfil",
            activo: true
        )
        let solicitud = SolicitudChatVLM(
            mensajes: [MensajeSolicitudVLM(rol: .usuario, texto: "Explica el problema")],
            razonamiento: .medium,
            perfil: perfil
        )
        #expect(solicitud.maxTokens == 8_192)
        #expect(CuerpoSolicitudFlujoVLM(solicitud).maxTokens == 8_192)
    }

    @Test("ServicioPruebaEndpointHarness no usa un max_tokens fijo bajo en su cuerpo de prueba")
    func pruebaEndpointUsaMaxTokensSuficiente() {
        #expect(ServicioPruebaEndpointHarness.maxTokensPrueba >= 2_048)
        #expect(ServicioPruebaEndpointHarness.maxTokensParaPrueba(perfil: nil) >= 2_048)
        let perfil = ParametrosChatPerfil(
            modelo: "inkling-2-mini",
            motor: "mlx",
            temperatura: 0.6,
            topP: 0.95,
            maxTokens: 6_144,
            sistema: "",
            plantilla: "",
            origenPlantilla: "motor",
            origen: "perfil",
            activo: true
        )
        #expect(ServicioPruebaEndpointHarness.maxTokensParaPrueba(perfil: perfil) == 6_144)
    }

    // MARK: - Slice 2: Métricas de razonamiento y dos TTFT

    @Test("MedidorRespuestaChatVLM mide por separado TTFT de razonamiento y TTFT de contenido")
    func medidorMideDosTTFTYConservaTokensRazonamiento() {
        var medidor = MedidorRespuestaChatVLM(comienzo: 100.0)
        medidor.registrar(.razonamiento("Paso 1: analizar el enunciado."), en: 100.4)
        medidor.registrar(.razonamiento(" Paso 2: verificar casos borde."), en: 100.9)
        medidor.registrar(.texto("La respuesta es 42."), en: 102.2)
        medidor.registrar(.metricas(MetricasRespuestaVLM(
            tokensEntrada: 120,
            tokensSalida: 460,
            prefillTokS: 380.0,
            decodeTokS: 54.5,
            tokensRazonamiento: 410
        )), en: 102.5)
        medidor.registrar(.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: "inkling-2-mini")), en: 102.6)

        #expect(medidor.metricas.primerTokenS != nil)
        #expect(abs((medidor.metricas.primerTokenS ?? 0) - 0.4) < 0.001)
        #expect(abs((medidor.metricas.primerTokenRazonamientoS ?? 0) - 0.4) < 0.001)
        #expect(abs((medidor.metricas.primerTokenContenidoS ?? 0) - 2.2) < 0.001)
        #expect(medidor.metricas.tokensRazonamiento == 410)

        let filas = FilasMetricasChatVLM.filas(medidor.metricas)
        #expect(filas.contains(FilaMetricaChatVLM(etiqueta: "Primera respuesta (razonamiento)", valor: "0,4 s")))
        #expect(filas.contains(FilaMetricaChatVLM(etiqueta: "Primera respuesta (contenido)", valor: "2,2 s")))
        #expect(filas.contains(FilaMetricaChatVLM(etiqueta: "Tokens de razonamiento", valor: "410 tokens")))
    }

    @Test("Si el modelo agota el límite razonando sin contenido, TTFT contenido queda sin dato y tokens de razonamiento toma los de salida")
    func medidorSinContenidoPorLimiteRazonando() {
        var medidor = MedidorRespuestaChatVLM(comienzo: 50.0)
        medidor.registrar(.razonamiento("Razonamiento largo..."), en: 50.6)
        medidor.registrar(.metricas(MetricasRespuestaVLM(tokensEntrada: 80, tokensSalida: 512)), en: 55.0)
        medidor.registrar(.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: true, modelo: "inkling-2-mini")), en: 55.1)

        #expect(abs((medidor.metricas.primerTokenRazonamientoS ?? 0) - 0.6) < 0.001)
        #expect(medidor.metricas.primerTokenContenidoS == nil)
        #expect(medidor.metricas.tokensRazonamiento == 512)

        let filas = FilasMetricasChatVLM.filas(medidor.metricas)
        #expect(filas.contains(FilaMetricaChatVLM(etiqueta: "Primera respuesta (razonamiento)", valor: "0,6 s")))
        #expect(filas.contains(FilaMetricaChatVLM(etiqueta: "Primera respuesta (contenido)", valor: "sin dato", tieneDato: false)))
        #expect(filas.contains(FilaMetricaChatVLM(etiqueta: "Tokens de razonamiento", valor: "512 tokens")))
    }

    // MARK: - Slice 3: SSE simulado con reasoning_content y finish_reason=length

    @Test("TransporteModeloDirectoVLM procesa SSE OpenAI con reasoning_content, content y métricas")
    func sseSimuladoConReasoningContentYContenido() async throws {
        ProtocoloRazonamientoFalso.eventos = """
        data: {"id":"cmpl-1","model":"inkling-2-mini","choices":[{"index":0,"delta":{"reasoning_content":"Analizo la pregunta. "},"finish_reason":null}]}

        data: {"id":"cmpl-1","model":"inkling-2-mini","choices":[{"index":0,"delta":{"reasoning_content":"Paso 2."},"finish_reason":null}]}

        data: {"id":"cmpl-1","model":"inkling-2-mini","choices":[{"index":0,"delta":{"content":"Respuesta final."},"finish_reason":null}]}

        data: {"id":"cmpl-1","model":"inkling-2-mini","choices":[{"index":0,"delta":{},"finish_reason":"stop"}],"usage":{"prompt_tokens":42,"completion_tokens":310,"completion_tokens_details":{"reasoning_tokens":280}}}

        data: [DONE]

        """
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ProtocoloRazonamientoFalso.self]
        let estado = try JSONDecoder().decode(EstadoServicioVLM.self, from: Data(#"""
        {"version_contrato":1,"estado":"activo","url":"http://127.0.0.1:8765/v1/chat","cabecera_token":"X-Gestor-Token","token":"efimero","modelo":"inkling-2-mini","guarda_contenido":false}
        """#.utf8))
        let transporte = TransporteModeloDirectoVLM(sesion: URLSession(configuration: config), estado: estado)
        let solicitud = SolicitudChatVLM(
            mensajes: [MensajeSolicitudVLM(rol: .usuario, texto: "Di hola")],
            razonamiento: .medium
        )

        var eventos: [EventoChatVLM] = []
        for try await ev in transporte.responder(solicitud) { eventos.append(ev) }

        let razonamientos = eventos.compactMap { ev -> String? in
            if case let .razonamiento(t) = ev { return t }
            return nil
        }
        let textos = eventos.compactMap { ev -> String? in
            if case let .texto(t) = ev { return t }
            return nil
        }
        let metricas = eventos.compactMap { ev -> MetricasRespuestaVLM? in
            if case let .metricas(m) = ev { return m }
            return nil
        }.last
        let fin = eventos.compactMap { ev -> FinRespuestaChatVLM? in
            if case let .fin(f) = ev { return f }
            return nil
        }.last

        #expect(razonamientos == ["Analizo la pregunta. ", "Paso 2."])
        #expect(textos == ["Respuesta final."])
        #expect(metricas?.tokensEntrada == 42)
        #expect(metricas?.tokensSalida == 310)
        #expect(metricas?.tokensRazonamiento == 280)
        #expect(fin?.truncado == false)
    }

    @Test("TransporteModeloDirectoVLM marca truncado cuando SSE termina razonando con finish_reason=length")
    func sseSimuladoAgotadoRazonandoConFinishReasonLength() async throws {
        ProtocoloRazonamientoFalso.eventos = """
        data: {"id":"cmpl-2","model":"inkling-2-mini","choices":[{"index":0,"delta":{"reasoning_content":"Pienso demasiado largo..."},"finish_reason":null}]}

        data: {"id":"cmpl-2","model":"inkling-2-mini","choices":[{"index":0,"delta":{},"finish_reason":"length"}],"usage":{"prompt_tokens":30,"completion_tokens":256}}

        data: [DONE]

        """
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ProtocoloRazonamientoFalso.self]
        let estado = try JSONDecoder().decode(EstadoServicioVLM.self, from: Data(#"""
        {"version_contrato":1,"estado":"activo","url":"http://127.0.0.1:8765/v1/chat","cabecera_token":"X-Gestor-Token","token":"efimero","modelo":"inkling-2-mini","guarda_contenido":false}
        """#.utf8))
        let transporte = TransporteModeloDirectoVLM(sesion: URLSession(configuration: config), estado: estado)
        let solicitud = SolicitudChatVLM(
            mensajes: [MensajeSolicitudVLM(rol: .usuario, texto: "Resuelve esto")],
            razonamiento: .high
        )

        var eventos: [EventoChatVLM] = []
        for try await ev in transporte.responder(solicitud) { eventos.append(ev) }

        let textos = eventos.compactMap { ev -> String? in
            if case let .texto(t) = ev { return t }
            return nil
        }
        let fin = eventos.compactMap { ev -> FinRespuestaChatVLM? in
            if case let .fin(f) = ev { return f }
            return nil
        }.last

        #expect(textos.isEmpty)
        #expect(fin?.truncado == true)
    }

    // MARK: - Slice 4: AlmacenChatVLM ante límite agotado razonando («Continuar» y «Subir el límite»)

    @MainActor
    @Test("Cuando el modelo agota el límite razonando, se guarda explicación y «Continuar» o «Subir el límite» permiten recuperarlo")
    func almacenManejaLimiteAgotadoContinuarYSubirLimite() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("p10-almacen-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let transporte = TransporteRazonamientoFalso(guion: [
            // Turno 1: agota el límite razonando sin contenido
            [
                .razonamiento("Razonamiento interrumpido al llegar al tope."),
                .metricas(MetricasRespuestaVLM(tokensEntrada: 50, tokensSalida: 512)),
                .fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: true, modelo: "inkling-2-mini")),
            ],
            // Turno 2 (tras «Subir el límite»): responde con más max_tokens
            [
                .razonamiento("Razonamiento completo."),
                .texto("Aquí tienes la respuesta completa."),
                .metricas(MetricasRespuestaVLM(tokensEntrada: 50, tokensSalida: 700, tokensRazonamiento: 400)),
                .fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: "inkling-2-mini")),
            ],
            // Turno 3 (tras «Continuar»): responde continuando
            [
                .texto("Continuación solicitada."),
                .metricas(MetricasRespuestaVLM(tokensEntrada: 90, tokensSalida: 40)),
                .fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: "inkling-2-mini")),
            ],
        ])

        let almacen = AlmacenChatVLM(
            transporte: transporte,
            repositorio: DirectorioConversacionesVLM(directorio: dir)
        )
        almacen.modelo = "inkling-2-mini"
        almacen.razonamiento = .medium
        almacen.perfilActivo = ParametrosChatPerfil(
            modelo: "inkling-2-mini", motor: "mlx", temperatura: 0.6, topP: 0.95,
            maxTokens: 1_024, sistema: "", plantilla: "", origenPlantilla: "motor",
            origen: "perfil", activo: true
        )
        almacen.texto = "Demuestra el teorema."
        await almacen.enviar()

        let mensajeAgotado = try #require(almacen.conversacionActiva?.mensajes.last)
        #expect(mensajeAgotado.agotadoRazonando)
        #expect(mensajeAgotado.texto.isEmpty)
        #expect(mensajeAgotado.razonamiento == "Razonamiento interrumpido al llegar al tope.")
        #expect(mensajeAgotado.metricas?.tokensRazonamiento == 512)
        #expect(almacen.estado == .truncado)

        // Acción «Subir el límite»
        await almacen.subirLimiteYReintentar()
        let solicitudesTrasSubir = transporte.solicitudes.withLock { $0 }
        #expect(solicitudesTrasSubir.count == 2)
        #expect(solicitudesTrasSubir[1].maxTokens > solicitudesTrasSubir[0].maxTokens)
        #expect(solicitudesTrasSubir[1].maxTokens >= 4_096)
        let mensajeRecuperado = try #require(almacen.conversacionActiva?.mensajes.last)
        #expect(mensajeRecuperado.texto == "Aquí tienes la respuesta completa.")
        #expect(!mensajeRecuperado.agotadoRazonando)

        // Acción «Continuar»
        await almacen.continuarTrasLimite()
        let solicitudesTrasContinuar = transporte.solicitudes.withLock { $0 }
        #expect(solicitudesTrasContinuar.count == 3)
        #expect(almacen.conversacionActiva?.mensajes.last?.texto == "Continuación solicitada.")
    }

    // MARK: - Slice 5: payload exacto de «Continuar» tras agotar el límite

    @MainActor
    @Test("«Continuar» reenvía el razonamiento truncado como turno previo y amplía max_tokens en el payload")
    func continuarReenviaRazonamientoParcialEnPayload() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("p10-continuar-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let razonamientoParcial = "Razonamiento truncado por el tope de tokens."
        let transporte = TransporteRazonamientoFalso(guion: [
            [
                .razonamiento(razonamientoParcial),
                .fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: true, modelo: "inkling-2-mini")),
            ],
            [
                .texto("La respuesta final coherente."),
                .fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: "inkling-2-mini")),
            ],
        ])
        let almacen = AlmacenChatVLM(
            transporte: transporte,
            repositorio: DirectorioConversacionesVLM(directorio: dir)
        )
        almacen.modelo = "inkling-2-mini"
        almacen.razonamiento = .medium
        almacen.perfilActivo = ParametrosChatPerfil(
            modelo: "inkling-2-mini", motor: "mtplx", temperatura: 0.2, topP: 0.95,
            maxTokens: 96, sistema: "", plantilla: "", origenPlantilla: "motor",
            origen: "perfil", activo: true
        )
        almacen.texto = "Compara Q4_0 y Q8_0 en la caché KV."
        await almacen.enviar()

        let agotado = try #require(almacen.conversacionActiva?.mensajes.last)
        #expect(agotado.agotadoRazonando)

        await almacen.continuarTrasLimite()

        let solicitudes = transporte.solicitudes.withLock { $0 }
        #expect(solicitudes.count == 2)
        let segunda = try #require(solicitudes.last)

        // El cuerpo exacto: el turno truncado no puede desaparecer del historial.
        #expect(segunda.maxTokens >= 4_096)
        #expect(segunda.mensajes.count == 3)
        #expect(segunda.mensajes.first?.rol == .usuario)
        let turnoPrevio = segunda.mensajes.indices.contains(1) ? segunda.mensajes[1] : nil
        #expect(turnoPrevio?.rol == .modelo)
        #expect(turnoPrevio?.texto.isEmpty == true)
        #expect(turnoPrevio?.razonamiento == razonamientoParcial)
        #expect(segunda.mensajes.last?.rol == .usuario)
        #expect(segunda.mensajes.last?.texto.contains("Continúa") == true)

        // Y en el JSON que viaja al ejecutor, el razonamiento parcial va como
        // mensaje `modelo` con el formato nativo de Inkling para contenido previo.
        let datos = try JSONEncoder().encode(CuerpoSolicitudFlujoVLM(segunda))
        let objeto = try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
        #expect(objeto["max_tokens"] as? Int == segunda.maxTokens)
        let mensajes = try #require(objeto["mensajes"] as? [[String: Any]])
        #expect(mensajes.count == 3)
        let textoPrevio = mensajes.indices.contains(1) ? mensajes[1]["texto"] as? String : nil
        #expect(textoPrevio?.contains("<|content_thinking|>\(razonamientoParcial)") == true)
        #expect(textoPrevio?.contains("<|content_text|>") == true)
    }

    // MARK: - Slice 6: payload exacto con contenido truncado no vacío y presets

    private struct MensajePayloadDecodificado: Decodable, Equatable {
        let rol: String
        let texto: String
        let imagenes: [String]
    }

    private struct CuerpoPayloadDecodificado: Decodable, Equatable {
        let mensajes: [MensajePayloadDecodificado]
        let maxTokens: Int
        let razonamiento: String
        let temperatura: Double
        let topP: Double?
        let sistema: String
        let plantilla: String
        let stream: Bool

        private enum CodingKeys: String, CodingKey {
            case mensajes, razonamiento, temperatura, sistema, plantilla, stream
            case maxTokens = "max_tokens"
            case topP = "top_p"
        }
    }

    @MainActor
    @Test("«Continuar» con razonamiento y contenido truncado no vacío envía el payload exacto completo")
    func continuarConRazonamientoYContenidoParcialEnviaPayloadExacto() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("p10-continuar-parcial-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let pregunta = "Compara Q4_0 y Q8_0 en la caché KV."
        let razonamientoParcial = "Paso 1: comparar memoria por token en Q4_0 frente a Q8_0."
        let contenidoParcial = "Q4_0 reduce a la mitad la memoria de la caché KV frente a Q8_0, aunque introduce"
        let transporte = TransporteRazonamientoFalso(guion: [
            [
                .razonamiento(razonamientoParcial),
                .texto(contenidoParcial),
                .fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: true, modelo: "inkling-2-mini")),
            ],
            [
                .texto(" algo más de error de cuantización en contextos largos."),
                .fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: "inkling-2-mini")),
            ],
        ])
        let almacen = AlmacenChatVLM(
            transporte: transporte,
            repositorio: DirectorioConversacionesVLM(directorio: dir)
        )
        almacen.modelo = "inkling-2-mini"
        almacen.razonamiento = .medium
        almacen.perfilActivo = ParametrosChatPerfil(
            modelo: "inkling-2-mini", motor: "mlx", temperatura: 0.2, topP: 0.95,
            maxTokens: 96, sistema: "Responde en español.", plantilla: "",
            origenPlantilla: "motor", origen: "perfil", activo: true
        )
        almacen.texto = pregunta
        await almacen.enviar()

        let truncado = try #require(almacen.conversacionActiva?.mensajes.last)
        #expect(truncado.truncado == true)
        #expect(truncado.texto == contenidoParcial)
        #expect(truncado.razonamiento == razonamientoParcial)

        await almacen.continuarTrasLimite()

        let solicitudes = transporte.solicitudes.withLock { $0 }
        #expect(solicitudes.count == 2)
        let segunda = try #require(solicitudes.last)
        let instruccionEsperada = "Continúa la respuesta exactamente donde se cortó, sin repetir lo anterior."

        // Verificación exacta en el modelo de solicitud (orden, ambos campos y max_tokens >= 4096).
        #expect(segunda.maxTokens >= 4_096)
        #expect(segunda.maxTokens == 4_096)
        #expect(segunda.mensajes == [
            MensajeSolicitudVLM(rol: .usuario, texto: pregunta),
            MensajeSolicitudVLM(rol: .modelo, texto: contenidoParcial, razonamiento: razonamientoParcial),
            MensajeSolicitudVLM(rol: .usuario, texto: instruccionEsperada),
        ])

        // Verificación exacta del JSON completo serializado al ejecutor.
        let datos = try JSONEncoder().encode(CuerpoSolicitudFlujoVLM(segunda))
        let payload = try JSONDecoder().decode(CuerpoPayloadDecodificado.self, from: datos)
        let turnoPrevioExacto = "<|content_thinking|>\(razonamientoParcial)<|end_message|>"
            + "<|message_model|><|content_text|>\(contenidoParcial)<|end_message|>"
        let esperado = CuerpoPayloadDecodificado(
            mensajes: [
                MensajePayloadDecodificado(rol: "usuario", texto: pregunta, imagenes: []),
                MensajePayloadDecodificado(rol: "modelo", texto: turnoPrevioExacto, imagenes: []),
                MensajePayloadDecodificado(rol: "usuario", texto: instruccionEsperada, imagenes: []),
            ],
            maxTokens: 4_096,
            razonamiento: "medium",
            temperatura: 0.2,
            topP: 0.95,
            sistema: segunda.sistema,
            plantilla: "",
            stream: true
        )
        #expect(payload == esperado)
        #expect(segunda.sistema.hasPrefix("Responde en español.\n\n"), "detrás va dónde está el modelo y qué no puede ver")
    }

    @Test("Presets y fallback de Comparar usan el max_tokens del perfil o, por defecto, al menos 4096")
    func presetsComparacionG8UsanMaxTokensDelPerfilOAlMenos4096() {
        for preset in PresetComparacion.allCases {
            #expect(preset.maxTokens >= 4_096)
            #expect(preset.maxTokens == SolicitudChatVLM.maxTokensPorDefecto)

            let sinPerfil = PerfilColumnaComparacion.preset(preset).parametrosEfectivos(perfilActivo: nil)
            #expect(sinPerfil.maxTokens >= 4_096)
            #expect(sinPerfil.maxTokens == SolicitudChatVLM.maxTokensPorDefecto)
        }

        let activoSinPerfil = PerfilColumnaComparacion.activo.parametrosEfectivos(perfilActivo: nil)
        #expect(activoSinPerfil.maxTokens >= 4_096)
        #expect(activoSinPerfil.maxTokens == SolicitudChatVLM.maxTokensPorDefecto)

        let perfil = ParametrosChatPerfil(
            modelo: "inkling-2-mini", motor: "mlx", temperatura: 0.6, topP: 0.95,
            maxTokens: 8_192, sistema: "", plantilla: "", origenPlantilla: "motor",
            origen: "perfil", activo: true
        )
        #expect(PerfilColumnaComparacion.activo.parametrosEfectivos(perfilActivo: perfil).maxTokens == 8_192)
        for preset in PresetComparacion.allCases {
            let conPerfil = PerfilColumnaComparacion.preset(preset).parametrosEfectivos(perfilActivo: perfil)
            #expect(conPerfil.maxTokens == 8_192)
        }
    }
}
