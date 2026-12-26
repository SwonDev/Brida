//
//  ClienteWebSocketRealtimeVoz.swift — transporte real del servicio local
//
//  Solo loopback y solo con el token efímero que devuelve el backend. El token
//  se mantiene en memoria durante la conexión; no se registra ni se guarda.
//  El protocolo de mensajes está en `ProtocoloRealtimeVoz`.
//

import Foundation

public enum ErrorWebSocketVoz: Error, Equatable, Sendable {
    case urlNoPermitida
}

public actor ClienteWebSocketRealtimeVoz: CanalRealtimeVoz {
    private let sesion: URLSession
    private var tarea: URLSessionWebSocketTask?

    public init(sesion: URLSession? = nil) {
        self.sesion = sesion ?? URLSession(configuration: Self.configuracionEfimeraSinProxy())
    }

    static func configuracionEfimeraSinProxy() -> URLSessionConfiguration {
        let configuracion = URLSessionConfiguration.ephemeral
        configuracion.connectionProxyDictionary = [:]
        configuracion.httpCookieStorage = nil
        configuracion.httpShouldSetCookies = false
        configuracion.httpCookieAcceptPolicy = .never
        configuracion.urlCache = nil
        configuracion.urlCredentialStorage = nil
        configuracion.requestCachePolicy = .reloadIgnoringLocalCacheData
        return configuracion
    }

    public func conectar(url: URL, token: String, cabecera: String) async throws {
        // Defensa en profundidad: la app ya valida, pero el transporte no debe
        // enviar nunca un token a un host que no sea loopback.
        guard EstadoServicioVoz.urlLoopback(url.absoluteString) != nil,
              cabecera == EstadoServicioVoz.cabeceraTokenPermitida else {
            throw ErrorWebSocketVoz.urlNoPermitida
        }
        var peticion = URLRequest(url: url)
        peticion.setValue(token, forHTTPHeaderField: cabecera)
        let nueva = sesion.webSocketTask(with: peticion)
        nueva.resume()
        tarea = nueva
    }

    public func enviar(texto: String) async throws {
        guard let tarea else { return }
        try await tarea.send(.string(texto))
    }

    public func enviar(audio: Data) async throws {
        guard let tarea else { return }
        try await tarea.send(.data(audio))
    }

    public func siguienteEvento() async throws -> EventoRealtimeVoz? {
        guard tarea != nil else { return nil }
        // Un marco que el protocolo no interpreta (control, ping o JSON
        // desconocido) no termina la sesión: se descarta y se sigue
        // escuchando. `ProtocoloRealtimeVoz.evento` ya registra el fallo.
        while true {
            guard let tarea else { return nil }
            let mensaje = try await tarea.receive()
            switch mensaje {
            case let .string(texto):
                if let evento = ProtocoloRealtimeVoz.evento(texto: texto) { return evento }
                continue
            case let .data(datos): return .audio(datos)
            default: return .fin
            }
        }
    }

    public func cerrar() async {
        let actual = tarea
        tarea = nil
        actual?.cancel(with: .goingAway, reason: nil)
    }
}
