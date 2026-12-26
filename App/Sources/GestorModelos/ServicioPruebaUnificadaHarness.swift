import Foundation
import GestorModelosCore

/// Comprueba la API unificada como la usan Claude Code y Codex: en streaming, con una herramienta y devolviendo su
/// resultado. La herramienta vive en memoria: la prueba no lee ni escribe archivos. Si el modelo está apagado, Brida lo enciende.
enum ServicioPruebaUnificadaHarness {
    typealias Credencial = @Sendable () async throws -> String

    private static let peticion = "Llama a \(ServicioPruebaEndpointHarness.nombreHerramienta) con {\"confirmacion\":\"Brida\"}."
    private static let resultadoHerramienta = "{\"ejecutada\":true,\"escritura\":false}"

    static func probar(
        protocolo: ProtocoloHarness,
        modelo: ModeloSnapshot,
        api: ApiUnificadaHarness,
        servidor: URL = ServidorGestor.vigente().url,
        sesion: URLSession = .shared,
        credencial: Credencial? = nil
    ) async throws -> ResultadoPruebaEndpointHarness {
        guard let formato = FormatoPruebaUnificada(protocolo) else { throw ErrorPruebaEndpointHarness.respuestaInvalida }

        try await ServicioPruebaEndpointHarness.esperarColaVacia(base: servidor, modelo: modelo, sesion: sesion)
        let clave = if let credencial { try await credencial() } else { try await pedirCredencial(api) }
        let primera = try await enviar(formato.primeraPeticion(modelo: modelo.idBackend, texto: peticion),
                                       a: api.base.appending(path: formato.ruta), clave: clave, formato: formato, sesion: sesion,
                                       espera: ServicioPruebaEndpointHarness.esperaRespuesta(modelo))
        guard let llamada = primera.llamada, llamada.nombre == ServicioPruebaEndpointHarness.nombreHerramienta,
              let argumentos = try? JSONSerialization.jsonObject(with: Data(llamada.argumentos.utf8)) as? [String: Any],
              argumentos["confirmacion"] as? String == "Brida" else {
            throw ErrorPruebaEndpointHarness.herramientaNoAdmitida
        }

        try await ServicioPruebaEndpointHarness.esperarColaVacia(base: servidor, modelo: modelo, sesion: sesion)
        let segunda = try await enviar(
            try formato.segundaPeticion(modelo: modelo.idBackend, texto: peticion, llamada: llamada, resultado: resultadoHerramienta),
            a: api.base.appending(path: formato.ruta), clave: clave, formato: formato, sesion: sesion)
        return ResultadoPruebaEndpointHarness(
            modelo: modelo.nombre, herramienta: llamada.nombre, ejecutadaEnMemoria: true,
            respuestaFinal: String(segunda.texto.trimmingCharacters(in: .whitespacesAndNewlines).prefix(180)))
    }

    /// La misma orden que lleva el perfil. La credencial llega por una tubería y no se guarda ni se muestra.
    static func pedirCredencial(
        _ api: ApiUnificadaHarness, limite: TimeInterval = 30
    ) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let proceso = Process()
            let salida = Pipe()
            proceso.executableURL = URL(filePath: api.control)
            proceso.arguments = api.argumentosCredencial
            proceso.standardInput = FileHandle.nullDevice
            proceso.standardOutput = salida
            proceso.standardError = FileHandle.nullDevice
            do { try proceso.run() } catch { throw ErrorPruebaEndpointHarness.sinCredencial }
            let corte = DispatchWorkItem { if proceso.isRunning { proceso.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + limite, execute: corte)
            let datos = salida.fileHandleForReading.readDataToEndOfFile()
            proceso.waitUntilExit()
            corte.cancel()
            let clave = String(decoding: datos, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard proceso.terminationStatus == 0, !clave.isEmpty, !clave.contains(where: \.isWhitespace) else {
                throw ErrorPruebaEndpointHarness.sinCredencial
            }
            return clave
        }.value
    }

    private static func enviar(
        _ cuerpo: [String: Any], a url: URL, clave: String, formato: FormatoPruebaUnificada, sesion: URLSession,
        espera: TimeInterval = 120
    ) async throws -> LectorPruebaUnificada {
        var solicitud = URLRequest(url: url)
        solicitud.httpMethod = "POST"
        solicitud.timeoutInterval = espera
        solicitud.setValue("application/json", forHTTPHeaderField: "Content-Type")
        solicitud.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        solicitud.setValue("Bearer \(clave)", forHTTPHeaderField: "Authorization")
        if formato == .messages { solicitud.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version") }
        solicitud.httpBody = try JSONSerialization.data(withJSONObject: cuerpo)
        do {
            let (bytes, respuesta) = try await sesion.bytes(for: solicitud)
            guard let http = respuesta as? HTTPURLResponse, http.statusCode == 200,
                  http.mimeType == "text/event-stream" else { throw ErrorPruebaEndpointHarness.respuestaInvalida }
            var lector = LectorPruebaUnificada(formato: formato)
            for try await linea in bytes.lines { try lector.leer(linea) }
            guard lector.completa else { throw ErrorPruebaEndpointHarness.respuestaInvalida }
            return lector
        } catch let error as ErrorPruebaEndpointHarness { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw ErrorPruebaEndpointHarness.servidorNoDisponible }
    }
}

struct LlamadaPruebaUnificada: Equatable, Sendable {
    let id: String
    let nombre: String
    var argumentos: String
}

enum FormatoPruebaUnificada: Sendable {
    case messages
    case responses

    init?(_ protocolo: ProtocoloHarness) {
        switch protocolo {
        case .anthropicMessages: self = .messages
        case .openAIResponses: self = .responses
        case .openAIChatCompletions, .noDocumentado, .requiereVerificacion: return nil
        }
    }

    var ruta: String { self == .messages ? "messages" : "responses" }

    private static let esquema: [String: Any] = [
        "type": "object",
        "properties": ["confirmacion": ["type": "string", "enum": ["Brida"]]],
        "required": ["confirmacion"],
        "additionalProperties": false,
    ]

    func primeraPeticion(modelo: String, texto: String) -> [String: Any] {
        var cuerpo = comun(modelo: modelo)
        let nombre = ServicioPruebaEndpointHarness.nombreHerramienta
        switch self {
        case .messages:
            cuerpo["messages"] = [["role": "user", "content": texto]]
            cuerpo["tool_choice"] = ["type": "tool", "name": nombre]
        case .responses:
            cuerpo["input"] = [["role": "user", "content": texto]]
            cuerpo["tool_choice"] = ["type": "function", "name": nombre]
        }
        return cuerpo
    }

    func segundaPeticion(
        modelo: String, texto: String, llamada: LlamadaPruebaUnificada, resultado: String
    ) throws -> [String: Any] {
        var cuerpo = comun(modelo: modelo)
        switch self {
        case .messages:
            let entrada = try JSONSerialization.jsonObject(with: Data(llamada.argumentos.utf8))
            cuerpo["messages"] = [
                ["role": "user", "content": texto],
                ["role": "assistant", "content": [
                    ["type": "tool_use", "id": llamada.id, "name": llamada.nombre, "input": entrada],
                ]],
                ["role": "user", "content": [
                    ["type": "tool_result", "tool_use_id": llamada.id, "content": resultado],
                ]],
            ] as [[String: Any]]
        case .responses:
            cuerpo["input"] = [
                ["role": "user", "content": texto],
                ["type": "function_call", "call_id": llamada.id, "name": llamada.nombre, "arguments": llamada.argumentos],
                ["type": "function_call_output", "call_id": llamada.id, "output": resultado],
            ]
        }
        return cuerpo
    }

    private func comun(modelo: String) -> [String: Any] {
        let nombre = ServicioPruebaEndpointHarness.nombreHerramienta
        let descripcion = "Valida una conexión de Brida sin leer ni escribir datos."
        let limite = ServicioPruebaEndpointHarness.maxTokensPrueba
        return switch self {
        case .messages:
            ["model": modelo, "stream": true, "max_tokens": limite,
             "tools": [["name": nombre, "description": descripcion, "input_schema": Self.esquema]]]
        case .responses:
            ["model": modelo, "stream": true, "max_output_tokens": limite, "store": false,
             "tools": [["type": "function", "name": nombre, "description": descripcion, "parameters": Self.esquema]]]
        }
    }
}

/// Junta los eventos SSE de una respuesta: la herramienta pedida, el texto y si llegó hasta el final.
struct LectorPruebaUnificada: Sendable {
    let formato: FormatoPruebaUnificada
    private(set) var llamada: LlamadaPruebaUnificada?
    private(set) var texto = ""
    private(set) var completa = false

    init(formato: FormatoPruebaUnificada) { self.formato = formato }

    mutating func leer(_ linea: String) throws {
        guard linea.hasPrefix("data:") else { return }
        let evento: [String: Any]?
        do {
            evento = try JSONSerialization.jsonObject(with: Data(linea.dropFirst(5).utf8)) as? [String: Any]
        } catch {
            throw ErrorPruebaEndpointHarness.respuestaInvalida
        }
        guard let evento, let tipo = evento["type"] as? String else { return }
        switch (formato, tipo) {
        case (.messages, "content_block_start"):
            guard let bloque = evento["content_block"] as? [String: Any], bloque["type"] as? String == "tool_use",
                  llamada == nil, let id = bloque["id"] as? String, let nombre = bloque["name"] as? String else { return }
            llamada = LlamadaPruebaUnificada(id: id, nombre: nombre, argumentos: "")
        case (.messages, "content_block_delta"):
            guard let delta = evento["delta"] as? [String: Any] else { return }
            if let parte = delta["partial_json"] as? String { llamada?.argumentos += parte }
            if let parte = delta["text"] as? String { texto += parte }
        case (.messages, "message_stop"), (.responses, "response.completed"):
            completa = true
        case (.responses, "response.output_text.delta"):
            texto += evento["delta"] as? String ?? ""
        case (.responses, "response.output_item.done"):
            guard let item = evento["item"] as? [String: Any], item["type"] as? String == "function_call",
                  llamada == nil, let id = item["call_id"] as? String, let nombre = item["name"] as? String,
                  let argumentos = item["arguments"] as? String else { return }
            llamada = LlamadaPruebaUnificada(id: id, nombre: nombre, argumentos: argumentos)
        default:
            return
        }
    }
}
