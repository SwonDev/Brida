//
//  ContratosServiciosVoz.swift
//
//  Estado de los servicios en loopback y eventos de los dos WebSocket. El
//  token de sesión vive solo en memoria y nunca se escribe en registros,
//  preferencias ni nombres de archivo. Los textos de la conversación no se
//  envían a ningún servicio externo.
//

import Foundation
import OSLog

public struct EstadoServicioVoz: Decodable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String
    public let urlTiempoReal: String?
    public let cabeceraToken: String?
    public var token: String?
    public let modelo: String?
    public let pid: Int?
    public let reposo_s: Int?
    public let muestreoHz: Int?
    public let muestrasPorTrama: Int?
    public let aplazadoMotivo: String?
    /// Se están creando los archivos que faltan, de 0 a 1: hay que volver a pedirlo hasta que acabe.
    public let preparando: Double?
    /// Solo al hablar con el Asistente, y si Sherry cabe entera.
    public let modeloAsistente: ModeloDeVoz?
    public let errorCodigo: String?
    public let errorMensaje: String?
    /// Base HTTP del servicio de voz y alias y voces del TTS caliente.
    public let urlHttp: String?
    public let modeloTts: String?
    public let vocesTts: [String]
    /// Los modelos elegidos para escuchar y para hablar en esta sesión.
    public let dictado: FichaModeloVoz?
    public let tts: FichaModeloVoz?

    private enum CodingKeys: String, CodingKey {
        case estado, pid, modelo, dictado, tts
        case urlHttp = "url_http"
        case modeloTts = "modelo_tts"
        case vocesTts = "voces_tts"
        case versionContrato = "version_contrato"
        case urlTiempoReal = "url_tiempo_real"
        case cabeceraToken = "cabecera_token"
        case token, reposo_s
        case muestreoHz = "muestreo_hz"
        case modeloAsistente = "modelo_asistente"
        case muestrasPorTrama = "muestras_por_trama"
        case aplazado = "aplazado"
        case error = "error"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = (try? c.decode(Int.self, forKey: .versionContrato)) ?? 0
        estado = (try? c.decode(String.self, forKey: .estado)) ?? "parado"
        urlTiempoReal = try? c.decodeIfPresent(String.self, forKey: .urlTiempoReal)
        cabeceraToken = try? c.decodeIfPresent(String.self, forKey: .cabeceraToken)
        token = try? c.decodeIfPresent(String.self, forKey: .token)
        modelo = try? c.decodeIfPresent(String.self, forKey: .modelo)
        pid = try? c.decodeIfPresent(Int.self, forKey: .pid)
        reposo_s = try? c.decodeIfPresent(Int.self, forKey: .reposo_s)
        muestreoHz = try? c.decodeIfPresent(Int.self, forKey: .muestreoHz)
        muestrasPorTrama = try? c.decodeIfPresent(Int.self, forKey: .muestrasPorTrama)
        let aplazado = try? c.decodeIfPresent(AplazadoServicio.self, forKey: .aplazado)
        aplazadoMotivo = aplazado?.motivo
        preparando = aplazado?.preparando.map { min(max($0, 0), 1) }
        modeloAsistente = (try? c.decodeIfPresent(ModeloDeVoz.self, forKey: .modeloAsistente)).flatMap { $0.esDeEsteMac ? $0 : nil }
        let error = try? c.decodeIfPresent(ErrorServicioVoz.self, forKey: .error)
        errorCodigo = error?.codigo
        errorMensaje = error?.mensaje
        urlHttp = try? c.decodeIfPresent(String.self, forKey: .urlHttp)
        modeloTts = try? c.decodeIfPresent(String.self, forKey: .modeloTts)
        vocesTts = (try? c.decodeIfPresent([String].self, forKey: .vocesTts)) ?? []
        dictado = try c.decodeIfPresent(FichaModeloVoz.self, forKey: .dictado)
        tts = try c.decodeIfPresent(FichaModeloVoz.self, forKey: .tts)
    }

    /// La base HTTP solo si es http a loopback, con puerto y sin nada más.
    public var urlHttpSegura: URL? {
        guard let urlHttp, let url = URL(string: urlHttp), url.scheme?.lowercased() == "http",
              let host = url.host?.lowercased(), ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              let puerto = url.port, (1...65535).contains(puerto), url.path.isEmpty || url.path == "/"
        else { return nil }
        return url
    }

    /// Hay TTS caliente servible: activo, con token, base HTTP segura y alias.
    public var ttsDisponible: Bool {
        estado == "activo" && token != nil && urlHttpSegura != nil && modeloTts != nil && cabeceraTokenSegura != nil
    }

    public var activo: Bool { estado == "activo" && urlSegura != nil && token != nil }

    /// La URL del servicio viene del backend; solo se conecta a loopback.
    public var urlSegura: URL? { Self.urlLoopback(urlTiempoReal) }
    public var url: URL? { urlSegura }

    public static let cabeceraTokenPermitida = "X-Gestor-Token"

    /// El backend no puede redirigir el token a otra cabecera.
    public var cabeceraTokenSegura: String? {
        guard let cabeceraToken, cabeceraToken == Self.cabeceraTokenPermitida else { return nil }
        return cabeceraToken
    }

    /// Copia sin credencial para conservar el estado tras parar el servicio.
    public func sinToken() -> EstadoServicioVoz {
        var copia = self
        copia.token = nil
        return copia
    }

    /// Esquema ws/wss, host de loopback, sin usuario/query/fragmento y con puerto.
    public static func urlLoopback(_ valor: String?) -> URL? {
        guard let valor, let url = URL(string: valor),
              let esquema = url.scheme?.lowercased(), esquema == "ws" || esquema == "wss",
              let host = url.host?.lowercased(),
              ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host),
              url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil,
              let puerto = url.port, (1...65535).contains(puerto) else { return nil }
        return url
    }
}

private struct AplazadoServicio: Decodable { let motivo: String?; let preparando: Double? }
private struct ErrorServicioVoz: Decodable { let codigo: String?; let mensaje: String? }

/// Con quién se conversa en vivo. SherryOmni tiene voces propias; Haru y Fish hablan con la voz de una grabación. Fish entiende
/// y contesta en inglés y chino, y necesita saber qué dice la grabación.
public enum ConversadorVoz: String, CaseIterable, Sendable {
    case sherry, haru, fish

    public var nombre: String {
        switch self {
        case .sherry: "SherryOmni"
        case .haru: "Haru"
        case .fish: "Fish Realtime1-Mini"
        }
    }
    /// Para el origen de cada turno.
    public var corto: String {
        switch self {
        case .sherry: "Sherry"
        case .haru: "Haru"
        case .fish: "Fish"
        }
    }
    public var usaGrabacion: Bool { self != .sherry }

    /// SherryOmni entera ocupa 34 GB: el servicio no la arranca en un Mac con menos de esta memoria.
    public static let memoriaMinimaSherry: UInt64 = 48 << 30

    /// Los que caben en este Mac, el recomendado primero.
    public static func disponibles(memoria: UInt64 = ProcessInfo.processInfo.physicalMemory) -> [ConversadorVoz] {
        allCases.filter { $0 != .sherry || memoria >= memoriaMinimaSherry }
    }
}

/// `haru-servicio iniciar --json-stdin`: voz de referencia, consentimiento, sistema y con quién se habla.
public struct EntradaHaruServicio: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let referencia: String
    public let consentimiento: String
    public let sistema: String?
    public let modelo: String?
    public let textoReferencia: String?

    private enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case referencia, consentimiento, sistema, modelo
        case textoReferencia = "texto_referencia"
    }

    public init(referencia: String, consentimiento: String, sistema: String? = nil,
                conversador: ConversadorVoz = .haru, textoReferencia: String = "") {
        self.referencia = referencia
        self.consentimiento = consentimiento
        self.sistema = sistema
        // Haru es el predeterminado del servicio y no usa el texto.
        modelo = conversador == .haru ? nil : conversador.rawValue
        self.textoReferencia = conversador == .haru ? nil : textoReferencia
    }
}

/// El modelo con que contesta el Asistente mientras se habla, si es la propia Sherry quien oye. Vive lo que la conversación.
public struct ModeloDeVoz: Decodable, Sendable, Equatable {
    /// Lleva la clave dentro: no se enseña ni se guarda.
    public let url: String
    public let id: String
    public let contexto: Int

    public init(url: String, id: String, contexto: Int) {
        (self.url, self.id, self.contexto) = (url, id, contexto)
    }

    /// Solo vale una dirección de este Mac.
    var esDeEsteMac: Bool {
        guard let u = URL(string: url), u.scheme == "http", u.host == "127.0.0.1", u.port != nil, u.user == nil, u.query == nil,
              u.fragment == nil else { return false }
        return !id.isEmpty && contexto > 0
    }
}

/// Las seis voces de SherryOmni. Son del modelo: no imitan a nadie y no piden grabación.
public enum VozSherry: String, CaseIterable, Codable, Sendable {
    case mateo, clara, dave, alba, bruno, piper

    public var nombre: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

/// `haru-servicio iniciar --json-stdin` para conversar con SherryOmni sin el Asistente: oye y contesta ella.
public struct EntradaConversacionSherry: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let modelo = "sherry"
    public let contesta = "sherry"
    public let voz: VozSherry
    public let sistema: String?

    private enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case modelo, contesta, voz, sistema
    }

    public init(voz: VozSherry, sistema: String = "") {
        self.voz = voz
        self.sistema = sistema.isEmpty ? nil : sistema
    }
}

/// `haru-servicio iniciar --json-stdin` para hablar con el Asistente: la voz y los nombres propios que puede oír.
public struct EntradaVozAsistente: Encodable, Sendable, Equatable {
    /// Los topes que aplica el servicio.
    public static let maximoNombres = 60, maximoNombre = 60

    public let versionContrato = 1
    public let modelo = "sherry"
    public let voz: VozSherry
    public let nombres: [String]
    /// El chat no usa herramientas: contesta el modelo que tenga elegido y Sherry solo pone la voz.
    public let soloVoz: Bool

    private enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case modelo, voz, nombres
        case soloVoz = "solo_voz"
    }

    public init(voz: VozSherry, nombres: [String] = [], soloVoz: Bool = false) {
        self.voz = voz
        self.soloVoz = soloVoz
        var admitidos: [String] = []
        for nombre in nombres.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
        where !nombre.isEmpty && nombre.count <= Self.maximoNombre && !nombre.contains(where: \.isNewline) && !admitidos.contains(nombre) {
            admitidos.append(nombre)
            if admitidos.count == Self.maximoNombres { break }
        }
        self.nombres = admitidos
    }
}

/// Eventos normalizados de los dos protocolos. El adaptador los traduce desde
/// OpenAI Realtime (dictado) y desde el JSON/binario de Haru.
public enum EventoRealtimeVoz: Sendable, Equatable {
    case listo
    /// Texto parcial del dictado o de lo que dice Haru.
    case textoParcial(String)
    /// Texto cerrado de una frase; se guarda en el transcript.
    case textoFinal(String)
    /// Audio de Haru (float32 little-endian, 24 kHz, mono).
    case audio(Data)
    /// Lo que ha dicho la persona. El mismo turno dos veces: el segundo texto sustituye al primero.
    /// `sinContexto`: transcrito sin saber de qué se hablaba. Es lo único que puede aprobar una acción.
    case oido(String, turno: Int, sinContexto: Bool = false)
    /// La persona ha interrumpido la respuesta: esto es lo que llegó a oír.
    case corta(String)
    /// Ha terminado de decir esa parte del turno; `entera`, si no se saltó nada.
    case acaba(turno: Int, parte: Int, entera: Bool)
    case fin
    case error(String)
}

/// Canal de transporte inyectable: la prueba usa un doble y nunca abre red.
public protocol CanalRealtimeVoz: Sendable {
    func conectar(url: URL, token: String, cabecera: String) async throws
    func enviar(texto: String) async throws
    func enviar(audio: Data) async throws
    func siguienteEvento() async throws -> EventoRealtimeVoz?
    func cerrar() async
}

/// Traducción de eventos del WebSocket a `EventoRealtimeVoz`. Pura y probada
/// sin servidor: el dictado usa los nombres de OpenAI Realtime y Haru los suyos.
public nonisolated enum ProtocoloRealtimeVoz {
    /// Registro propio de la voz: un marco no interpretable deja rastro sin
    /// mezclarse con los fallos de la copia.
    private static let registro = Logger(subsystem: IdentidadBrida.aplicacion, category: "voz")

    /// Un marco que no es JSON válido se descarta (el protocolo permite marcos de
    /// control que aquí no se interpretan), pero el descarte queda registrado con
    /// su causa: antes se perdía sin dejar rastro y la sesión parecía colgada.
    public nonisolated static func evento(texto: String) -> EventoRealtimeVoz? {
        guard let datos = texto.data(using: .utf8) else { return nil }
        let objeto: [String: Any]
        do {
            guard let crudo = try JSONSerialization.jsonObject(with: datos) as? [String: Any] else {
                return nil
            }
            objeto = crudo
        } catch {
            registro.error("Marco de voz no interpretable (\(texto.count, privacy: .public) caracteres): \(error.localizedDescription, privacy: .public)")
            return nil
        }
        if let tipo = objeto["tipo"] as? String {   // Haru full-duplex
            switch tipo {
            case "listo": return .listo
            case "texto": return .textoFinal(objeto["texto"] as? String ?? "")
            case "oido":
                guard let turno = objeto["turno"] as? Int, let oido = objeto["texto"] as? String, !oido.isEmpty else { return nil }
                return .oido(oido, turno: turno, sinContexto: objeto["sin_contexto"] as? Bool ?? false)
            case "corta": return .corta(objeto["texto"] as? String ?? "")
            case "acaba":
                guard let turno = objeto["turno"] as? Int, let parte = objeto["parte"] as? Int else { return nil }
                return .acaba(turno: turno, parte: parte, entera: objeto["entera"] as? Bool == true)
            case "fin": return .fin
            case "error":
                let detalle = (objeto["codigo"] as? String) ?? TextosZona02e.t("core.backend-cliente-servicios-voz.error-servicio")
                return .error(detalle)
            default: return nil
            }
        }
        guard let tipo = objeto["type"] as? String else { return nil }   // OpenAI Realtime
        switch tipo {
        case "session.created": return .listo
        case "conversation.item.input_audio_transcription.delta":
            return .textoParcial(objeto["delta"] as? String ?? "")
        case "conversation.item.input_audio_transcription.completed":
            return .textoFinal(objeto["transcript"] as? String ?? "")
        case "error":
            let detalle = ((objeto["error"] as? [String: Any])?["message"] as? String).map { FrasesServicio.compartidas.t($0) } ?? TextosZona02e.t("core.backend-cliente-servicios-voz.error-servicio")
            return .error(detalle)
        default: return nil
        }
    }

    /// Evento de arranque del dictado. No se pide VAD: la app envía el audio
    /// en bloques y decide cuándo cerrar el turno.
    public nonisolated static let eventoInicioDictado =
        #"{"type":"session.update","session":{"audio":{"input":{"format":{"type":"audio/pcm","rate":24000}},"turn_detection":null}}}"#

    /// Cierra el turno del dictado: el servicio transcribe lo que falte y
    /// responde con el texto completo.
    public nonisolated static let eventoCierreDictado = #"{"type":"input_audio_buffer.commit"}"#

    /// Haru cierra la conversación con este único mensaje de texto.
    public nonisolated static let eventoFin = #"{"tipo":"fin"}"#

    /// Lo que hay que decir en el turno, según se escribe. Cada cosa lleva su `parte`: el servicio la devuelve al acabarla.
    public nonisolated static func eventoDi(_ texto: String, turno: Int, parte: Int) -> String {
        mensaje(["tipo": "di", "texto": texto, "turno": turno, "parte": parte])
    }

    /// Ya no hay más que decir en esa parte.
    /// `pregunta`: esa parte pide permiso, así que lo siguiente que se oiga se transcribe a ciegas.
    public nonisolated static func eventoDicho(turno: Int, parte: Int, pregunta: Bool = false) -> String {
        mensaje(["tipo": "dicho", "turno": turno, "parte": parte].merging(pregunta ? ["pregunta": true] : [:]) { $1 })
    }

    /// Que se calle ya.
    public nonisolated static func eventoCalla(turno: Int) -> String { mensaje(["tipo": "calla", "turno": turno]) }

    private nonisolated static func mensaje(_ objeto: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: objeto, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}
