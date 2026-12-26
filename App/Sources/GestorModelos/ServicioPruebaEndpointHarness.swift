import Foundation
import GestorModelosCore

struct ResultadoPruebaEndpointHarness: Sendable, Equatable {
    let modelo: String
    let herramienta: String
    let ejecutadaEnMemoria: Bool
    let respuestaFinal: String
}

enum ErrorPruebaEndpointHarness: Error, Sendable, Equatable, LocalizedError {
    case endpointNoLocal
    case servidorNoDisponible
    case modeloNoActivo
    case colaAgotada(Int)
    case herramientaNoAdmitida
    case respuestaInvalida
    case estadoNoConfirmado
    case sinCredencial

    var errorDescription: String? {
        switch self {
        case .endpointNoLocal:
            TextosZona02c.t("harness.endpoint-no-local")
        case .servidorNoDisponible:
            TextosZona02c.t("harness.endpoint-sin-respuesta")
        case .modeloNoActivo:
            TextosZona02c.t("harness.modelo-no-activo")
        case let .colaAgotada(cantidad):
            TextosZona02c.t("harness.cola-agotada", "\(cantidad)")
        case .herramientaNoAdmitida:
            TextosZona02c.t("harness.herramienta-no-admitida")
        case .respuestaInvalida:
            TextosZona02c.t("harness.respuesta-invalida")
        case .estadoNoConfirmado:
            TextosZona02c.t("harness.estado-no-confirmado")
        case .sinCredencial:
            TextosZona02c.t("harness.error-credencial")
        }
    }
}

/// Hace un turno Chat Completions que fuerza una herramienta local en memoria.
/// No lee ni escribe archivos ni envía datos de la persona. Si el modelo está apagado, lo enciende el servidor de Brida.
enum ServicioPruebaEndpointHarness {
    static let nombreHerramienta = "brida_validar_endpoint"
    private static let tiempoEsperaCola: TimeInterval = 30 * 60
    private static let intervaloConsultaCola: TimeInterval = 10
    /// Límite generoso para que modelos razonadores no agoten los tokens antes de responder.
    static let maxTokensPrueba = SolicitudChatVLM.maxTokensPorDefecto

    /// Cuánto se espera una respuesta: encender antes un modelo grande lleva minutos.
    static func esperaRespuesta(_ modelo: ModeloSnapshot) -> TimeInterval { modelo.activo ? 120 : 900 }

    static func maxTokensParaPrueba(perfil: ParametrosChatPerfil?) -> Int {
        perfil?.maxTokens ?? maxTokensPrueba
    }

    static func probar(endpoint: String, modelo: ModeloSnapshot,
                       perfil: ParametrosChatPerfil? = nil,
                       esperaMaxima: TimeInterval = tiempoEsperaCola,
                       intervaloConsulta: TimeInterval = intervaloConsultaCola,
                       dormir: @MainActor @Sendable (TimeInterval) async throws -> Void = { segundos in
                           try await Task.sleep(nanoseconds: UInt64(max(0, segundos) * 1_000_000_000))
                       }) async throws -> ResultadoPruebaEndpointHarness {
        let base = try validarEndpoint(endpoint)
        let health = try await obtenerHealth(base: base)
        if let modeloActivo = health["model"] as? String,
           !coincideModelo(modeloActivo, con: modelo) {
            throw ErrorPruebaEndpointHarness.modeloNoActivo
        }
        // Algunos servidores OpenAI-compatible dejan `health.model` a null si
        // publican varios modelos; el snapshot activo de `estado-app` y el ID
        // único de /models permiten mantener la selección sin cargar ni cambiar
        // modelo.
        let idModeloAPI = try await comprobarModeloPublicado(base: base, modelo: modelo)

        // Espera de forma pasiva; no cancela ni interrumpe otras sesiones.
        try await esperarColaVacia(base: base, modelo: modelo,
                                   esperaMaxima: esperaMaxima,
                                   intervaloConsulta: intervaloConsulta,
                                   dormir: dormir)
        guard try await comprobarModeloPublicado(base: base, modelo: modelo) == idModeloAPI else {
            throw ErrorPruebaEndpointHarness.modeloNoActivo
        }

        let maxTokens = maxTokensParaPrueba(perfil: perfil)
        let llamada = try await enviar(base: base, modelo: idModeloAPI,
                                       mensajes: [["role": "user", "content":
                                           "Llama a brida_validar_endpoint con {\"confirmacion\":\"Brida\"}."]],
                                       incluirHerramienta: true,
                                       maxTokens: maxTokens,
                                       espera: esperaRespuesta(modelo))
        guard let call = llamada.toolCall,
              call.nombre == nombreHerramienta,
              call.id.isEmpty == false else {
            throw ErrorPruebaEndpointHarness.herramientaNoAdmitida
        }
        let argumentos = try JSONSerialization.jsonObject(with: Data(call.argumentos.utf8)) as? [String: Any]
        guard argumentos?["confirmacion"] as? String == "Brida" else {
            throw ErrorPruebaEndpointHarness.herramientaNoAdmitida
        }
        let resultadoHerramienta = "{\"ejecutada\":true,\"escritura\":false}"
        let mensajes = [
            ["role": "user", "content": "Llama a brida_validar_endpoint con {\"confirmacion\":\"Brida\"}."],
            ["role": "assistant", "tool_calls": [
                ["id": call.id, "type": "function", "function": ["name": call.nombre, "arguments": call.argumentos]],
            ]],
            ["role": "tool", "tool_call_id": call.id, "content": resultadoHerramienta],
        ] as [[String: Any]]
        // Cada POST se serializa con el trabajo de otros harnesses. Un timeout
        // de POST no se reintenta: el servidor podría seguir procesándolo.
        try await esperarColaVacia(base: base, modelo: modelo,
                                   esperaMaxima: esperaMaxima,
                                   intervaloConsulta: intervaloConsulta,
                                   dormir: dormir)
        guard try await comprobarModeloPublicado(base: base, modelo: modelo) == idModeloAPI else {
            throw ErrorPruebaEndpointHarness.modeloNoActivo
        }
        let final = try await enviar(base: base, modelo: idModeloAPI,
                                     mensajes: mensajes, incluirHerramienta: false,
                                     maxTokens: maxTokens)
        let respuesta = final.texto?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ResultadoPruebaEndpointHarness(modelo: modelo.nombre,
                                              herramienta: call.nombre,
                                              ejecutadaEnMemoria: true,
                                              respuestaFinal: String(respuesta.prefix(180)))
    }

    static func esperarColaVacia(
        esperaMaxima: TimeInterval,
        intervaloConsulta: TimeInterval,
        obtenerEnVuelo: @MainActor @Sendable () async throws -> Int,
        dormir: @MainActor @Sendable (TimeInterval) async throws -> Void
    ) async throws {
        var restante = max(0, esperaMaxima)
        while true {
            try Task.checkCancellation()
            let cantidad = try await obtenerEnVuelo()
            guard cantidad >= 0 else { throw ErrorPruebaEndpointHarness.estadoNoConfirmado }
            if cantidad == 0 { return }
            guard restante > 0 else { throw ErrorPruebaEndpointHarness.colaAgotada(cantidad) }
            let pausa = min(max(0.01, intervaloConsulta), restante)
            try await dormir(pausa)
            restante -= pausa
        }
    }

    static func esperarColaVacia(
        base: URL,
        modelo: ModeloSnapshot,
        esperaMaxima: TimeInterval = tiempoEsperaCola,
        intervaloConsulta: TimeInterval = intervaloConsultaCola,
        sesion: URLSession = .shared,
        dormir: @MainActor @Sendable (TimeInterval) async throws -> Void = { segundos in
            try await Task.sleep(nanoseconds: UInt64(max(0, segundos) * 1_000_000_000))
        }
    ) async throws {
        try await esperarColaVacia(
            esperaMaxima: esperaMaxima,
            intervaloConsulta: intervaloConsulta,
            obtenerEnVuelo: {
                let health = try await obtenerHealth(base: base, sesion: sesion)
                if let nombreModelo = health["model"] as? String,
                   !coincideModelo(nombreModelo, con: modelo) {
                    throw ErrorPruebaEndpointHarness.modeloNoActivo
                }
                guard let cantidad = entero(health["en_vuelo"]) else {
                    throw ErrorPruebaEndpointHarness.estadoNoConfirmado
                }
                return cantidad
            },
            dormir: dormir
        )
    }

    private struct LlamadaHerramienta {
        let id: String
        let nombre: String
        let argumentos: String
    }

    private struct RespuestaChat {
        let toolCall: LlamadaHerramienta?
        let texto: String?
    }

    private static func validarEndpoint(_ texto: String) throws -> URL {
        guard let url = URL(string: texto.trimmingCharacters(in: .whitespacesAndNewlines)),
              let componentes = URLComponents(url: url, resolvingAgainstBaseURL: false),
              componentes.scheme == "http",
              let host = componentes.host?.lowercased(),
              ["127.0.0.1", "localhost", "::1"].contains(host),
              componentes.user == nil, componentes.password == nil,
              componentes.query == nil, componentes.fragment == nil,
              componentes.path.hasSuffix("/v1") else {
            throw ErrorPruebaEndpointHarness.endpointNoLocal
        }
        return url
    }

    private static func obtenerHealth(base: URL, sesion: URLSession = .shared) async throws -> [String: Any] {
        var componentes = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        componentes.path = String(componentes.path.dropLast("/v1".count)) + "/health"
        guard let url = componentes.url else { throw ErrorPruebaEndpointHarness.endpointNoLocal }
        var solicitud = URLRequest(url: url)
        solicitud.httpMethod = "GET"
        solicitud.timeoutInterval = 30
        do {
            let (datos, respuesta) = try await sesion.data(for: solicitud)
            guard (respuesta as? HTTPURLResponse)?.statusCode == 200,
                  let objeto = try JSONSerialization.jsonObject(with: datos) as? [String: Any] else {
                throw ErrorPruebaEndpointHarness.servidorNoDisponible
            }
            return objeto
        } catch let error as ErrorPruebaEndpointHarness { throw error }
        catch { throw ErrorPruebaEndpointHarness.servidorNoDisponible }
    }

    private static func comprobarModeloPublicado(base: URL, modelo: ModeloSnapshot) async throws -> String {
        let url = base.appending(path: "models")
        var solicitud = URLRequest(url: url)
        solicitud.httpMethod = "GET"
        solicitud.timeoutInterval = 30
        do {
            let (datos, respuesta) = try await URLSession.shared.data(for: solicitud)
            guard (respuesta as? HTTPURLResponse)?.statusCode == 200,
                  let objeto = try JSONSerialization.jsonObject(with: datos) as? [String: Any],
                  let modelos = objeto["data"] as? [[String: Any]] else {
                throw ErrorPruebaEndpointHarness.servidorNoDisponible
            }
            let candidatos = modelos.compactMap { $0["id"] as? String }
                .filter { coincideModelo($0, con: modelo) }
            guard candidatos.count == 1, let idPublicado = candidatos.first else {
                throw ErrorPruebaEndpointHarness.modeloNoActivo
            }
            return idPublicado
        } catch let error as ErrorPruebaEndpointHarness { throw error }
        catch { throw ErrorPruebaEndpointHarness.servidorNoDisponible }
    }

    private static func enviar(base: URL, modelo: String, mensajes: [[String: Any]],
                               incluirHerramienta: Bool,
                               maxTokens: Int = maxTokensPrueba,
                               espera: TimeInterval = 120) async throws -> RespuestaChat {
        var solicitud = URLRequest(url: base.appending(path: "chat/completions"))
        solicitud.httpMethod = "POST"
        solicitud.timeoutInterval = espera
        solicitud.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var cuerpo: [String: Any] = [
            "model": modelo,
            "messages": mensajes,
            "temperature": 0,
            "max_tokens": maxTokens,
        ]
        if incluirHerramienta {
            cuerpo["tools"] = [[
                "type": "function",
                "function": [
                    "name": nombreHerramienta,
                    "description": "Valida una conexión de Brida sin leer ni escribir datos.",
                    "parameters": [
                        "type": "object",
                        "properties": ["confirmacion": ["type": "string", "enum": ["Brida"]]],
                        "required": ["confirmacion"],
                        "additionalProperties": false,
                    ],
                ],
            ]]
            cuerpo["tool_choice"] = ["type": "function", "function": ["name": nombreHerramienta]]
        }
        solicitud.httpBody = try JSONSerialization.data(withJSONObject: cuerpo)
        do {
            let (datos, respuesta) = try await URLSession.shared.data(for: solicitud)
            guard (respuesta as? HTTPURLResponse)?.statusCode == 200,
                  let objeto = try JSONSerialization.jsonObject(with: datos) as? [String: Any],
                  let choices = objeto["choices"] as? [[String: Any]],
                  let message = choices.first?["message"] as? [String: Any] else {
                throw ErrorPruebaEndpointHarness.respuestaInvalida
            }
            let call = (message["tool_calls"] as? [[String: Any]])?.first.flatMap { valor -> LlamadaHerramienta? in
                guard let id = valor["id"] as? String,
                      let funcion = valor["function"] as? [String: Any],
                      let nombre = funcion["name"] as? String,
                      let argumentos = funcion["arguments"] as? String else { return nil }
                return LlamadaHerramienta(id: id, nombre: nombre, argumentos: argumentos)
            }
            return RespuestaChat(toolCall: call, texto: message["content"] as? String)
        } catch let error as ErrorPruebaEndpointHarness { throw error }
        catch { throw ErrorPruebaEndpointHarness.servidorNoDisponible }
    }

    nonisolated private static func entero(_ valor: Any?) -> Int? {
        guard let numero = valor as? NSNumber else { return nil }
        return numero.intValue
    }

    nonisolated private static func coincideModelo(_ estado: String, con modelo: ModeloSnapshot) -> Bool {
        let estadoNormalizado = normalizar(estado)
        return [modelo.idBackend, modelo.idBackend.split(separator: "/").last.map(String.init) ?? "",
                modelo.nombre].map(normalizar).contains(where: { !$0.isEmpty && $0 == estadoNormalizado })
    }

    nonisolated private static func normalizar(_ texto: String) -> String {
        texto.lowercased().filter(\.isLetterOrNumber)
    }
}

private extension Character {
    nonisolated var isLetterOrNumber: Bool { isLetter || isNumber }
}
