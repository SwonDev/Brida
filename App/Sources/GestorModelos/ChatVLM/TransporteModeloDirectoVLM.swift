//
//  TransporteModeloDirectoVLM.swift — transporte del chat al servicio del modelo directo
//
//  El historial se entrega solo al endpoint HTTP de loopback. El runner se
//  limita a estado, inicio y parada; nunca recibe mensajes ni imágenes. La
//  respuesta llega por SSE y se traduce a eventos tipados de `TransporteChat`.
//

import Foundation
import GestorModelosCore
import Synchronization

actor TransporteModeloDirectoVLM: TransporteChat, ServicioModeloVLM {
    private let backend: BackendCliente
    private let sesion: URLSession
    private let topeFlujo: Int
    private var tareaActual: URLSessionTask?
    /// Estado del servicio tal como lo dejó la última consulta o arranque: de ahí salen el endpoint y el token.
    private let estadoRef: Mutex<EstadoServicioVLM?>

    init(backend: BackendCliente = BackendCliente(), sesion: URLSession? = nil,
         topeFlujo: Int = 16 * 1024 * 1024, estado: EstadoServicioVLM? = nil) {
        self.backend = backend
        self.topeFlujo = topeFlujo
        self.estadoRef = Mutex(estado)
        if let sesion {
            self.sesion = sesion
        } else {
            let configuracion = URLSessionConfiguration.ephemeral
            configuracion.connectionProxyDictionary = [:]
            configuracion.httpCookieStorage = nil
            configuracion.httpShouldSetCookies = false
            configuracion.httpCookieAcceptPolicy = .never
            configuracion.urlCache = nil
            configuracion.urlCredentialStorage = nil
            configuracion.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.sesion = URLSession(configuration: configuracion)
        }
    }

    func estadoServicio() async throws -> EstadoServicioVLM {
        let estado = try await backend.vlmServicioEstado()
        estadoRef.withLock { $0 = estado }
        return estado
    }

    func iniciarServicio(modelo: String) async throws -> EstadoServicioVLM {
        let estado = try await backend.vlmServicioIniciar(modelo: modelo)
        estadoRef.withLock { $0 = estado }
        return estado
    }

    func pararServicio() async throws -> EstadoServicioVLM {
        let estado = try await backend.vlmServicioParar()
        estadoRef.withLock { $0 = estado }
        return estado
    }

    /// SSE opt-in del servicio. El token efímero viaja solo en la cabecera del
    /// loopback; el contenido nunca pasa por el runner ni por los registros.
    nonisolated func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
        let (flujo, continuacion) = AsyncThrowingStream<EventoChatVLM, Error>.makeStream()
        let trabajo = Task {
            do {
                guard let estado = estadoRef.withLock({ $0 }) else {
                    throw ErrorChatVLM.detalle(TextosZona02a.t("zona02a.chatvlmtransportemodelodirectovl.001"))
                }
                try await self.transmitir(solicitud, con: estado) { continuacion.yield($0) }
                continuacion.finish()
            } catch {
                continuacion.finish(throwing: error)
            }
        }
        continuacion.onTermination = { _ in trabajo.cancel() }
        return flujo
    }

    func detener() async {
        tareaActual?.cancel()
        tareaActual = nil
    }

    private func transmitir(_ solicitud: SolicitudChatVLM, con estado: EstadoServicioVLM,
                            emitir: @Sendable (EventoChatVLM) -> Void) async throws {
        guard estado.guardaContenido == false else { throw ErrorChatVLM.servicioNoEfimero }
        guard let url = estado.urlSegura else { throw ErrorChatVLM.urlNoPermitida }
        guard estado.cabeceraToken == EstadoServicioVLM.cabeceraPermitida,
              let token = estado.token, !token.isEmpty else { throw ErrorChatVLM.cabeceraNoPermitida }
        guard estado.estado == "activo" else { throw ErrorChatVLM.detalle(TextosZona02a.t("zona02a.chatvlmtransportemodelodirectovl.006")) }

        let cuerpo: Data
        do {
            cuerpo = try JSONEncoder().encode(CuerpoSolicitudFlujoVLM(solicitud))
        } catch { throw ErrorChatVLM.respuestaNoValida }
        guard cuerpo.count <= ErrorChatVLM.maximoCuerpo else { throw ErrorChatVLM.cuerpoDemasiadoGrande }

        var peticion = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData,
                                  timeoutInterval: 900)
        peticion.httpMethod = "POST"
        peticion.httpBody = cuerpo
        peticion.setValue("application/json", forHTTPHeaderField: "Content-Type")
        peticion.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        peticion.setValue(token, forHTTPHeaderField: EstadoServicioVLM.cabeceraPermitida)

        let (eventosRed, continuacion) = AsyncStream<EventoRedVLM>.makeStream()
        let delegado = DelegadoFlujoVLM(continuacion: continuacion)
        let tarea = sesion.dataTask(with: peticion)
        tarea.delegate = delegado
        tarea.resume()
        tareaActual = tarea
        defer { tarea.cancel(); tareaActual = nil; continuacion.finish() }

        var respuesta: URLResponse?
        var datosJSON = Data()
        var recibidos = 0
        let parser = ParserSSEVLM()

        func entregar(_ salida: SalidaParserSSE) throws -> Bool {
            switch salida {
            case let .token(texto, razonando):
                emitir(razonando ? .razonamiento(texto) : .texto(texto))
                return false
            case let .final(datos):
                Self.emitirRespuesta(try Self.decodificar(datos), emitir: emitir)
                return true
            case let .finalOpenAI(metricas, truncado, modelo):
                if let metricas { emitir(.metricas(metricas)) }
                emitir(.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: truncado, modelo: modelo)))
                return true
            case let .error(datos):
                let errorStream = try JSONDecoder().decode(DetalleStreamChatVLM.self, from: datos)
                if errorStream.codigo == "ocupado" { throw ErrorChatVLM.ocupado }
                throw ErrorChatVLM.detalle(Self.mensajeErrorServicio(codigo: errorStream.codigo,
                                                                     mensaje: errorStream.mensaje))
            case .none:
                return false
            }
        }

        var iterador = eventosRed.makeAsyncIterator()
        while let eventoRed = await iterador.next() {
            switch eventoRed {
            case .respuesta(let recibida):
                respuesta = recibida
            case .datos(let datos):
                if respuesta == nil { continue }
                // El servicio es local, pero un flujo corrupto o enorme no debe
                // crecer sin límite en memoria: el mismo tope que el cuerpo.
                recibidos += datos.count
                if recibidos > topeFlujo {
                    tarea.cancel()
                    throw ErrorChatVLM.cuerpoDemasiadoGrande
                }
                if let http = respuesta as? HTTPURLResponse,
                   !(http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased().contains("text/event-stream") {
                    datosJSON.append(datos)
                    continue
                }
                for salida in parser.agregar(datos) {
                    if try entregar(salida) { return }
                }
            case .fin(let errorRed):
                if let errorRed {
                    if let urlError = errorRed as? URLError, urlError.code == .cancelled {
                        throw CancellationError()
                    }
                    throw ErrorChatVLM.transporte
                }
            }
        }
        if Task.isCancelled {
            tarea.cancel()
            throw CancellationError()
        }

        guard let http = respuesta as? HTTPURLResponse else { throw ErrorChatVLM.respuestaNoValida }
        if http.statusCode == 409 { throw ErrorChatVLM.ocupado }
        if http.statusCode == 413 { throw ErrorChatVLM.cuerpoDemasiadoGrande }
        guard http.statusCode == 200 else { throw ErrorChatVLM.transporte }
        if !(http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased().contains("text/event-stream") {
            Self.emitirRespuesta(try Self.decodificar(datosJSON), emitir: emitir)
            return
        }
        if try entregar(parser.terminar()) { return }
        throw ErrorChatVLM.respuestaNoValida
    }

    /// Un backend sin SSE entrega una respuesta completa: sus cifras y su cierre.
    nonisolated private static func emitirRespuesta(_ respuesta: RespuestaChatVLM,
                                                    emitir: (EventoChatVLM) -> Void) {
        if let metricas = respuesta.metricas { emitir(.metricas(metricas)) }
        emitir(.fin(FinRespuestaChatVLM(texto: respuesta.respuesta, razonamiento: respuesta.razonamiento,
                                        truncado: respuesta.truncado, modelo: respuesta.modelo)))
    }

    nonisolated private static func decodificar(_ datos: Data) throws -> RespuestaChatVLM {
        let resultado = try JSONDecoder().decode(RespuestaChatVLM.self, from: datos)
        guard resultado.guardaContenido == false else { throw ErrorChatVLM.servicioNoEfimero }
        if resultado.errorCodigo == "ocupado" { throw ErrorChatVLM.ocupado }
        guard resultado.estado == nil || resultado.estado == "ok",
              resultado.versionContrato == 0 || resultado.versionContrato == 1 else {
            throw ErrorChatVLM.respuestaNoValida
        }
        return resultado
    }
}

nonisolated private struct DeltaStreamChatVLM: Decodable, Sendable {
    let canal: String
    let delta: String
}

extension TransporteModeloDirectoVLM {
    /// Texto para la persona: qué pasó y qué puede hacer. El detalle técnico del servicio va al final.
    nonisolated static func mensajeErrorServicio(codigo: String?, mensaje: String?) -> String {
        // El servicio de un modelo arranca sin el idioma de la app y lo explica en español.
        let mensaje = mensaje.map { FrasesServicio.compartidas.t($0) }
        let detalle = mensaje.map { TextosZona02a.t("zona02a.chatvlmtransportemodelodirectovl.002", String(describing: ($0))) } ?? ""
        switch codigo {
        case "modelo":
            return TextosZona02a.t("zona02a.chatvlmtransportemodelodirectovl.003", String(describing: (detalle)))
        case "entrada":
            return TextosZona02a.t("zona02a.chatvlmtransportemodelodirectovl.004", String(describing: (detalle)))
        default:
            return mensaje ?? TextosZona02a.t("zona02a.chatvlmtransportemodelodirectovl.005")
        }
    }
}

nonisolated private struct DetalleStreamChatVLM: Decodable, Sendable {
    let codigo: String?
    let mensaje: String?
}

/// Cuerpo exacto que viaja al ejecutor VLM. No es `private`: el test de contrato
/// lo codifica para comprobar que el perfil se aplana y no se anida.
nonisolated struct CuerpoSolicitudFlujoVLM: Encodable, Sendable {
    let mensajes: [MensajeSolicitudVLM]
    let maxTokens: Int
    let razonamiento: RazonamientoVLM
    let temperatura: Double
    let topP: Double?
    let topK: Int?
    let repeticion: Double?
    let minP: Double?
    let semilla: Int?
    let presencia: Double?
    let frecuencia: Double?
    let sistema: String
    let plantilla: String
    let stream = true

    init(_ solicitud: SolicitudChatVLM) {
        mensajes = solicitud.mensajes
        if let perfil = solicitud.perfil {
            maxTokens = solicitud.maxTokens
            temperatura = solicitud.temperatura
            topP = solicitud.topP
            topK = perfil.topK
            repeticion = perfil.repeticion
            minP = perfil.minP
            semilla = perfil.semilla
            presencia = perfil.presencia
            frecuencia = perfil.frecuencia
            sistema = solicitud.sistema
            plantilla = perfil.plantilla
        } else {
            maxTokens = solicitud.maxTokens
            temperatura = solicitud.temperatura
            topP = solicitud.topP
            topK = nil
            repeticion = nil
            minP = nil
            semilla = nil
            presencia = nil
            frecuencia = nil
            sistema = solicitud.sistema
            plantilla = ""
        }
        razonamiento = solicitud.razonamiento.paraConversar
    }

    /// El ejecutor tiene un allowlist cerrado: un campo no admitido se OMITE, nunca se envía `null`.
    func encode(to codificador: Encoder) throws {
        var c = codificador.container(keyedBy: CodingKeys.self)
        try c.encode(mensajes, forKey: .mensajes)
        try c.encode(maxTokens, forKey: .maxTokens)
        try c.encode(razonamiento, forKey: .razonamiento)
        try c.encode(temperatura, forKey: .temperatura)
        try c.encode(sistema, forKey: .sistema)
        try c.encode(plantilla, forKey: .plantilla)
        try c.encode(stream, forKey: .stream)
        try c.encodeIfPresent(topP, forKey: .topP)
        try c.encodeIfPresent(topK, forKey: .topK)
        try c.encodeIfPresent(repeticion, forKey: .repeticion)
        try c.encodeIfPresent(minP, forKey: .minP)
        try c.encodeIfPresent(semilla, forKey: .semilla)
        try c.encodeIfPresent(presencia, forKey: .presencia)
        try c.encodeIfPresent(frecuencia, forKey: .frecuencia)
    }

    private enum CodingKeys: String, CodingKey {
        case mensajes, razonamiento, temperatura, sistema, plantilla, stream
        case repeticion, semilla, presencia, frecuencia
        case maxTokens = "max_tokens"
        case topP = "top_p", topK = "top_k", minP = "min_p"
    }
}

nonisolated private enum EventoRedVLM: Sendable {
    case respuesta(URLResponse)
    case datos(Data)
    case fin(Error?)
}

nonisolated private enum SalidaParserSSE: Sendable {
    case token(String, Bool)
    case final(Data)
    case finalOpenAI(MetricasRespuestaVLM?, Bool, String?)
    case error(Data)
    case none
}

nonisolated private struct ChunkSSEOpenAI: Decodable, Sendable {
    struct Choice: Decodable, Sendable {
        struct Delta: Decodable, Sendable {
            let content: String?
            let reasoningContent: String?
            let reasoning: String?

            private enum CodingKeys: String, CodingKey {
                case content, reasoning
                case reasoningContent = "reasoning_content"
            }
        }

        let delta: Delta?
        let finishReason: String?

        private enum CodingKeys: String, CodingKey {
            case delta
            case finishReason = "finish_reason"
        }
    }

    struct Usage: Decodable, Sendable {
        struct DetallesSalida: Decodable, Sendable {
            let reasoningTokens: Int?

            private enum CodingKeys: String, CodingKey {
                case reasoningTokens = "reasoning_tokens"
            }
        }

        let promptTokens: Int?
        let completionTokens: Int?
        let reasoningTokens: Int?
        let completionTokensDetails: DetallesSalida?

        private enum CodingKeys: String, CodingKey {
            case promptTokens = "prompt_tokens"
            case completionTokens = "completion_tokens"
            case reasoningTokens = "reasoning_tokens"
            case completionTokensDetails = "completion_tokens_details"
        }
    }

    struct Timings: Decodable, Sendable {
        let promptPerSecond: Double?
        let predictedPerSecond: Double?

        private enum CodingKeys: String, CodingKey {
            case promptPerSecond = "prompt_per_second"
            case predictedPerSecond = "predicted_per_second"
        }
    }

    let model: String?
    let choices: [Choice]?
    let usage: Usage?
    let timings: Timings?
}

/// Parser incremental de SSE: soporta el formato (`event: token/final/error`) y tramas
/// OpenAI-compatible (`data: {choices: [{delta: {reasoning_content, content}}]}` + `[DONE]`).
nonisolated private final class ParserSSEVLM: @unchecked Sendable {
    private var buffer = ""
    private var evento = ""
    private var lineas: [String] = []
    private var esOpenAI = false
    private var modeloOpenAI: String?
    private var truncadoOpenAI = false
    private var metricasOpenAI: MetricasRespuestaVLM?

    func agregar(_ datos: Data) -> [SalidaParserSSE] {
        buffer.append(String(decoding: datos, as: UTF8.self))
        var salidas: [SalidaParserSSE] = []
        while let corte = buffer.range(of: "\n\n") {
            let bloque = String(buffer[buffer.startIndex..<corte.lowerBound])
            buffer.removeSubrange(buffer.startIndex..<corte.upperBound)
            salidas.append(contentsOf: procesar(bloque))
        }
        return salidas
    }

    func terminar() -> SalidaParserSSE {
        if !buffer.isEmpty {
            let bloque = buffer
            buffer = ""
            if let ultima = procesar(bloque).last { return ultima }
        }
        if esOpenAI {
            return .finalOpenAI(metricasOpenAI, truncadoOpenAI, modeloOpenAI)
        }
        return .none
    }

    private func procesar(_ bloque: String) -> [SalidaParserSSE] {
        for lineaParcial in bloque.split(separator: "\n", omittingEmptySubsequences: false) {
            let limpia = lineaParcial.trimmingCharacters(in: .whitespacesAndNewlines)
            if limpia.isEmpty { continue }
            if limpia.hasPrefix("event:") {
                evento = String(limpia.dropFirst("event:".count)).trimmingCharacters(in: .whitespaces)
            } else if limpia.hasPrefix("data:") {
                lineas.append(String(limpia.dropFirst("data:".count)).trimmingCharacters(in: .whitespaces))
            }
        }
        guard !lineas.isEmpty || !evento.isEmpty else { return [] }
        let nombre = evento
        let textoDatos = lineas.joined(separator: "\n")
        let datos = Data(textoDatos.utf8)
        evento = ""
        lineas = []
        if !nombre.isEmpty {
            switch nombre {
            case "token":
                guard let trozo = try? JSONDecoder().decode(DeltaStreamChatVLM.self, from: datos),
                      !trozo.delta.isEmpty else { return [] }
                return [.token(trozo.delta, trozo.canal == "razonamiento")]
            case "final": return [.final(datos)]
            case "error": return [.error(datos)]
            default: return []
            }
        }
        // Formato OpenAI SSE (sin cabecera `event:`).
        if textoDatos == "[DONE]" {
            esOpenAI = true
            return [.finalOpenAI(metricasOpenAI, truncadoOpenAI, modeloOpenAI)]
        }
        guard let chunk = try? JSONDecoder().decode(ChunkSSEOpenAI.self, from: datos) else { return [] }
        esOpenAI = true
        if let modelo = chunk.model, !modelo.isEmpty { modeloOpenAI = modelo }
        if let usage = chunk.usage {
            var m = metricasOpenAI ?? MetricasRespuestaVLM()
            if let prompt = usage.promptTokens { m.tokensEntrada = prompt }
            if let comp = usage.completionTokens { m.tokensSalida = comp }
            if let raz = usage.completionTokensDetails?.reasoningTokens ?? usage.reasoningTokens {
                m.tokensRazonamiento = raz
            }
            metricasOpenAI = m
        }
        if let timings = chunk.timings {
            var m = metricasOpenAI ?? MetricasRespuestaVLM()
            if let prefill = timings.promptPerSecond { m.prefillTokS = prefill }
            if let decode = timings.predictedPerSecond { m.decodeTokS = decode }
            metricasOpenAI = m
        }
        var salidas: [SalidaParserSSE] = []
        if let choice = chunk.choices?.first {
            if choice.finishReason == "length" { truncadoOpenAI = true }
            if let raz = choice.delta?.reasoningContent ?? choice.delta?.reasoning, !raz.isEmpty {
                salidas.append(.token(raz, true))
            }
            if let content = choice.delta?.content, !content.isEmpty {
                salidas.append(.token(content, false))
            }
        }
        return salidas
    }
}

/// Puente entre el `URLSessionDataTask` y el consumidor async: entrega la
/// cabecera, los trozos SSE y el cierre. Rechaza redirecciones para que el
/// token efímero nunca salga del loopback.
nonisolated private final class DelegadoFlujoVLM: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let continuacion: AsyncStream<EventoRedVLM>.Continuation

    init(continuacion: AsyncStream<EventoRedVLM>.Continuation) {
        self.continuacion = continuacion
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        continuacion.yield(.respuesta(response))
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        continuacion.yield(.datos(data))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        continuacion.yield(.fin(error))
        continuacion.finish()
    }
}
