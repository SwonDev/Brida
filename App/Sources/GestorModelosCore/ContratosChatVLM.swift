//
//  ContratosChatVLM.swift — contratos efímeros del chat con visión en la app
//
//  El servicio devuelve su credencial solo en memoria. Las conversaciones
//  persistidas usan tipos separados y nunca incluyen este estado.
//

import Foundation

public enum RazonamientoVLM: String, CaseIterable, Codable, Sendable {
    /// Lo que traiga el modelo. Solo con herramientas: es con lo que se mide que elige bien entre ellas.
    case auto
    case off, low, medium, high

    /// Los que entiende el servicio de «Solo conversar».
    public static let sinHerramientas: [RazonamientoVLM] = [.off, .low, .medium, .high]
    public var paraConversar: RazonamientoVLM { self == .auto ? .off : self }
}

public struct ModeloServicioVLM: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let nombre: String
    public let picoGib: Double?
    public let nota: String?

    private enum CodingKeys: String, CodingKey {
        case id, nombre, nota
        case picoGib = "pico_gib"
    }
}

public struct EstadoServicioVLM: Decodable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String
    public let url: String?
    public let cabeceraToken: String?
    public let token: String?
    public let modelo: String?
    public let modelos: [ModeloServicioVLM]
    public let defecto: String?
    public let guardaContenido: Bool?
    public let aplazadoMotivo: String?
    public let errorCodigo: String?
    public let errorMensaje: String?
    /// Máximo de tokens de salida que declara el servicio para este modelo (`max_tokens`); nil si no lo publica.
    public let maxTokens: Int?

    private enum CodingKeys: String, CodingKey {
        case estado, url, token, modelo, modelos, defecto
        case versionContrato = "version_contrato"
        case cabeceraToken = "cabecera_token"
        case guardaContenido = "guarda_contenido"
        case maxTokens = "max_tokens"
        case aplazado, error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = (try? c.decode(Int.self, forKey: .versionContrato)) ?? 0
        estado = (try? c.decode(String.self, forKey: .estado)) ?? "parado"
        url = try? c.decodeIfPresent(String.self, forKey: .url)
        cabeceraToken = try? c.decodeIfPresent(String.self, forKey: .cabeceraToken)
        token = try? c.decodeIfPresent(String.self, forKey: .token)
        modelo = try? c.decodeIfPresent(String.self, forKey: .modelo)
        modelos = (try? c.decode([ModeloServicioVLM].self, forKey: .modelos)) ?? []
        defecto = try? c.decodeIfPresent(String.self, forKey: .defecto)
        guardaContenido = try? c.decodeIfPresent(Bool.self, forKey: .guardaContenido)
        let aplazado = try? c.decodeIfPresent(DetalleServicioVLM.self, forKey: .aplazado)
        aplazadoMotivo = aplazado?.motivo
        let error = try? c.decodeIfPresent(DetalleServicioVLM.self, forKey: .error)
        errorCodigo = error?.codigo
        errorMensaje = error?.mensaje
        maxTokens = (try? c.decodeIfPresent(Int.self, forKey: .maxTokens)).flatMap { $0 > 0 ? $0 : nil }
    }

    public static let cabeceraPermitida = "X-Gestor-Token"

    public var urlSegura: URL? { Self.urlLoopbackHTTP(url) }

    public var activoYSeguro: Bool {
        estado == "activo"
            && urlSegura != nil
            && cabeceraToken == Self.cabeceraPermitida
            && !(token ?? "").isEmpty
            && guardaContenido == false
    }

    /// URL exacta del servicio: HTTP, loopback, puerto y ruta fija. Rechaza
    /// credenciales, consultas y fragmentos antes de enviar el token.
    public static func urlLoopbackHTTP(_ valor: String?) -> URL? {
        guard let valor, let componentes = URLComponents(string: valor),
              componentes.scheme?.lowercased() == "http",
              let host = componentes.host?.lowercased(),
              ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host),
              componentes.user == nil, componentes.password == nil,
              componentes.query == nil, componentes.fragment == nil,
              let puerto = componentes.port, (1...65535).contains(puerto),
              componentes.percentEncodedPath == "/v1/chat",
              let url = componentes.url else { return nil }
        return url
    }
}

private struct DetalleServicioVLM: Decodable {
    let codigo: String?
    let mensaje: String?
    let motivo: String?
}

public struct EntradaIniciarVLM: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let modelo: String

    private enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case modelo
    }

    public init(modelo: String) { self.modelo = modelo }
}

public enum RolSolicitudVLM: String, Encodable, Sendable, Equatable {
    case usuario
    case modelo
}

public struct MensajeSolicitudVLM: Encodable, Sendable, Equatable {
    public let rol: RolSolicitudVLM
    public let texto: String
    public let imagenes: [String]
    /// Razonamiento parcial de un turno que agotó `max_tokens`. Se reenvía como
    /// contexto previo para que «Continuar» no empiece de cero.
    public let razonamiento: String?
    /// Qué mensaje de la conversación es, con lo que decía. No viaja: una sesión que ya guarda la conversación la usa para
    /// saber si sigue siendo la misma o si la persona la ha editado, regenerado o ramificado.
    public let clave: String

    public init(rol: RolSolicitudVLM, texto: String, imagenes: [String] = [], razonamiento: String? = nil,
                clave: String? = nil) {
        self.rol = rol
        self.texto = texto
        self.imagenes = imagenes
        self.razonamiento = razonamiento
        self.clave = clave ?? texto
    }

    /// Lo que se manda; `clave` no viaja.
    public static func == (uno: Self, otro: Self) -> Bool {
        uno.rol == otro.rol && uno.texto == otro.texto && uno.imagenes == otro.imagenes && uno.razonamiento == otro.razonamiento
    }

    /// El ejecutor VLM admite un allowlist cerrado de claves por mensaje: `{rol, texto, imagenes}`.
    /// El razonamiento previo se entrega dentro de `texto` con el formato nativo de Inkling 2
    /// (`<|content_thinking|>…<|end_message|><|message_model|><|content_text|>…<|end_message|>`),
    /// documentado en su plantilla de chat. Así el turno truncado vuelve en el payload sin
    /// añadir una clave que el ejecutor rechazaría.
    public func encode(to codificador: Encoder) throws {
        var c = codificador.container(keyedBy: CodingKeys.self)
        try c.encode(rol, forKey: .rol)
        if let razonamiento, !razonamiento.isEmpty {
            let previo = "<|content_thinking|>\(razonamiento)<|end_message|>"
                + "<|message_model|><|content_text|>\(texto)<|end_message|>"
            try c.encode(previo, forKey: .texto)
        } else {
            try c.encode(texto, forKey: .texto)
        }
        try c.encode(imagenes, forKey: .imagenes)
    }

    private enum CodingKeys: String, CodingKey {
        case rol, texto, imagenes
    }
}

public struct SolicitudChatVLM: Encodable, Sendable, Equatable {
    /// Valor generoso por defecto si no hay perfil, suficiente para modelos que razonan.
    public static let maxTokensPorDefecto = 4_096

    public let versionContrato = 1
    public let mensajes: [MensajeSolicitudVLM]
    public let maxTokens: Int
    public let razonamiento: RazonamientoVLM
    public let temperatura: Double
    public let topP: Double?
    public let sistema: String
    /// Perfil activo del modelo. Opcional para no romper transportes ni fixtures antiguas.
    public let perfil: ParametrosChatPerfil?

    private enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case mensajes, razonamiento, temperatura, perfil, sistema
        case topP = "top_p"
        case maxTokens = "max_tokens"
    }

    public init(mensajes: [MensajeSolicitudVLM], maxTokens: Int? = nil,
                razonamiento: RazonamientoVLM, temperatura: Double? = nil, topP: Double? = nil,
                sistema: String? = nil,
                perfil: ParametrosChatPerfil? = nil) {
        self.mensajes = mensajes
        self.maxTokens = maxTokens ?? perfil?.maxTokens ?? Self.maxTokensPorDefecto
        self.razonamiento = razonamiento
        self.temperatura = temperatura ?? perfil?.temperatura ?? 0
        self.topP = topP ?? perfil?.topP
        self.sistema = sistema ?? perfil?.sistema ?? ""
        self.perfil = perfil
    }
}

public struct RespuestaChatVLM: Decodable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String?
    public let modelo: String?
    public let respuesta: String?
    public let razonamiento: String?
    public let truncado: Bool
    public let guardaContenido: Bool?
    public let metricas: MetricasRespuestaVLM?
    public let errorCodigo: String?
    public let errorMensaje: String?

    private enum CodingKeys: String, CodingKey {
        case estado, modelo, respuesta, razonamiento, truncado, error, metricas
        case versionContrato = "version_contrato"
        case guardaContenido = "guarda_contenido"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = (try? c.decode(Int.self, forKey: .versionContrato)) ?? 0
        estado = try? c.decodeIfPresent(String.self, forKey: .estado)
        modelo = try? c.decodeIfPresent(String.self, forKey: .modelo)
        respuesta = try? c.decodeIfPresent(String.self, forKey: .respuesta)
        razonamiento = try? c.decodeIfPresent(String.self, forKey: .razonamiento)
        truncado = (try? c.decode(Bool.self, forKey: .truncado)) ?? false
        guardaContenido = try? c.decodeIfPresent(Bool.self, forKey: .guardaContenido)
        metricas = try? c.decodeIfPresent(MetricasRespuestaVLM.self, forKey: .metricas)
        let error = try? c.decodeIfPresent(DetalleServicioVLM.self, forKey: .error)
        errorCodigo = error?.codigo
        errorMensaje = error?.mensaje
    }
}

/// Cifras de una respuesta. El servicio publica las del motor; el primer token lo mide el cliente desde la
/// petición. Lo que no llega queda en `nil` y la interfaz lo dice («no medido»).
public struct MetricasRespuestaVLM: Codable, Sendable, Equatable {
    public var primerTokenS: TimeInterval?
    /// TTFT al primer token de razonamiento, medido por el cliente.
    public var primerTokenRazonamientoS: TimeInterval?
    /// TTFT al primer token de contenido, medido por el cliente.
    public var primerTokenContenidoS: TimeInterval?
    public var tokensEntrada: Int?
    public var tokensSalida: Int?
    /// Tokens consumidos en razonamiento cuando el motor o el flujo los distinguen.
    public var tokensRazonamiento: Int?
    public var prefillTokS: Double?
    public var decodeTokS: Double?
    /// `true` cuando Brida calcula la velocidad con tokens del gateway y tiempo de cliente.
    public var decodeTokSCalculado: Bool?
    public var memoriaModeloGib: Double?
    public var memoriaPicoGib: Double?

    public init(primerTokenS: TimeInterval? = nil, tokensEntrada: Int? = nil, tokensSalida: Int? = nil,
                prefillTokS: Double? = nil, decodeTokS: Double? = nil, memoriaModeloGib: Double? = nil,
                memoriaPicoGib: Double? = nil, decodeTokSCalculado: Bool? = nil,
                primerTokenRazonamientoS: TimeInterval? = nil, primerTokenContenidoS: TimeInterval? = nil,
                tokensRazonamiento: Int? = nil) {
        self.primerTokenS = primerTokenS
        self.primerTokenRazonamientoS = primerTokenRazonamientoS
        self.primerTokenContenidoS = primerTokenContenidoS
        self.tokensEntrada = tokensEntrada
        self.tokensSalida = tokensSalida
        self.tokensRazonamiento = tokensRazonamiento
        self.prefillTokS = prefillTokS
        self.decodeTokS = decodeTokS
        self.decodeTokSCalculado = decodeTokSCalculado
        self.memoriaModeloGib = memoriaModeloGib
        self.memoriaPicoGib = memoriaPicoGib
    }

    private enum CodingKeys: String, CodingKey {
        case primerTokenS = "primer_token_s"
        case primerTokenRazonamientoS = "primer_token_razonamiento_s"
        case primerTokenContenidoS = "primer_token_contenido_s"
        case tokensEntrada = "prompt_tokens"
        case tokensSalida = "tokens"
        case tokensRazonamiento = "reasoning_tokens"
        case prefillTokS = "prefill_tok_s"
        case decodeTokS = "tok_s"
        case decodeTokSCalculado = "decode_tok_s_calculado"
        case memoriaModeloGib = "memoria_modelo_gib"
        case memoriaPicoGib = "pico_gib"
    }
}

public enum ErrorChatVLM: Error, Sendable, Equatable {
    public static let maximoImagen = 8 * 1024 * 1024
    public static let maximoCuerpo = 16 * 1024 * 1024

    case detalle(String)
    case urlNoPermitida
    case cabeceraNoPermitida
    case servicioNoEfimero
    case aplazado(String)
    case ocupado
    case cuerpoDemasiadoGrande
    case imagenNoValida(String)
    case respuestaNoValida
    case transporte
}
