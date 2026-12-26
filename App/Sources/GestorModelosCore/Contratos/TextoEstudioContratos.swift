//
//  TextoEstudioContratos.swift — contrato JSON de `texto-estudio --json-stdin`
//
//  Espejo de `backend/gestor_modelos/texto_estudio.py`: la app pide el estado de los LLM
//  locales, enciende uno o genera texto con él. Los nombres de campo son los del
//  contrato (snake_case en el cable) y los errores traen código fijo y mensaje propio.
//

import Foundation

/// Regla de un parámetro básico de generación de texto tal como la publica el contrato.
public struct ReglaParametroTexto: Codable, Sendable, Equatable {
    public let min: Double
    public let max: Double
    public let defecto: Double
    public let paso: Double
    public let tipo: String

    public init(min: Double, max: Double, defecto: Double, paso: Double, tipo: String) {
        self.min = min
        self.max = max
        self.defecto = defecto
        self.paso = paso
        self.tipo = tipo
    }
}

/// LLM de texto instalado en este Mac con su estado de servicio (solo lectura).
public struct ModeloTextoLocal: Codable, Sendable, Equatable, Identifiable {
    public let ident: String
    public let nombre: String
    public let motor: String
    public let motores: [String]
    public let puerto: Int?
    public let cargado: Bool
    public let enVuelo: Int
    public let instalado: Bool
    public let vision: Bool
    public let contexto: Int?
    public let pesosGib: Double?

    public var id: String { ident }

    public enum CodingKeys: String, CodingKey {
        case ident, nombre, motor, motores, puerto, cargado, instalado, vision, contexto
        case enVuelo = "en_vuelo"
        case pesosGib = "pesos_gib"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ident = c.valorTolerante(String.self, .ident) ?? ""
        nombre = c.valorTolerante(String.self, .nombre) ?? ident
        motor = c.valorTolerante(String.self, .motor) ?? ""
        motores = c.valorTolerante([String].self, .motores) ?? []
        puerto = c.opcionalTolerante(Int.self, .puerto)
        cargado = c.opcionalTolerante(Bool.self, .cargado) ?? false
        enVuelo = c.opcionalTolerante(Int.self, .enVuelo) ?? 0
        instalado = c.opcionalTolerante(Bool.self, .instalado) ?? true
        vision = c.opcionalTolerante(Bool.self, .vision) ?? false
        contexto = c.opcionalTolerante(Int.self, .contexto)
        pesosGib = c.opcionalTolerante(Double.self, .pesosGib)
    }

    private init(_ otro: ModeloTextoLocal, cargado: Bool, enVuelo: Int, contexto: Int?) {
        ident = otro.ident
        nombre = otro.nombre
        motor = otro.motor
        motores = otro.motores
        puerto = otro.puerto
        self.cargado = cargado
        self.enVuelo = enVuelo
        instalado = otro.instalado
        vision = otro.vision
        self.contexto = contexto
        pesosGib = otro.pesosGib
    }

    /// El mismo modelo con otra carga: la que dice `ModelosEnMarcha`.
    func con(cargado: Bool, trabajando: Bool, contexto: Int?) -> ModeloTextoLocal {
        ModeloTextoLocal(self, cargado: cargado, enVuelo: trabajando ? max(1, enVuelo) : 0, contexto: contexto)
    }
}

/// Modelo que produjo el texto: identidad local, puerto de servicio y motor.
public struct ModeloUsadoTexto: Codable, Sendable, Equatable {
    public let ident: String
    public let puerto: Int?
    public let motor: String

    public init(ident: String, puerto: Int?, motor: String) {
        self.ident = ident
        self.puerto = puerto
        self.motor = motor
    }
}

/// Medidas de la generación de texto devueltas por el contrato.
public struct MetricasTextoEstudio: Codable, Sendable, Equatable {
    public let caracteres: Int
    public let palabras: Int
    public let tokensSalida: Int?
    public let duracionS: Double

    public enum CodingKeys: String, CodingKey {
        case caracteres, palabras
        case tokensSalida = "tokens_salida"
        case duracionS = "duracion_s"
    }

    public init(caracteres: Int, palabras: Int, tokensSalida: Int?, duracionS: Double) {
        self.caracteres = caracteres
        self.palabras = palabras
        self.tokensSalida = tokensSalida
        self.duracionS = duracionS
    }
}

/// Error tipado del contrato: `entrada`, `contenido`, `sin-modelo`, `ocupado`, `salida-vacia`, `motor` u `orden`.
public struct ErrorTextoEstudio: Decodable, Sendable, Equatable {
    public let codigo: String
    public let mensaje: String

    public init(codigo: String, mensaje: String) {
        self.codigo = codigo
        self.mensaje = mensaje
    }
}

/// Sobre de respuesta. Todos los campos lógicos están siempre presentes en el cable; la
/// decodificación tolera campos ausentes para poder leer también los errores del despachador.
public struct RespuestaTextoEstudio: Decodable, Sendable, Equatable {
    public let versionContrato: Int
    public let accion: String?
    public let estado: String
    public let modelos: [ModeloTextoLocal]
    public let parametros: [String: ReglaParametroTexto]?
    public let texto: String?
    public let modelo: ModeloUsadoTexto?
    public let metricas: MetricasTextoEstudio?
    public let error: ErrorTextoEstudio?

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case accion, estado, modelos, parametros, texto, modelo, metricas, error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = c.opcionalTolerante(Int.self, .versionContrato) ?? 0
        accion = c.opcionalTolerante(String.self, .accion)
        estado = c.opcionalTolerante(String.self, .estado) ?? "error"
        modelos = c.opcionalTolerante([ModeloTextoLocal].self, .modelos) ?? []
        parametros = c.opcionalTolerante([String: ReglaParametroTexto].self, .parametros)
        texto = c.opcionalTolerante(String.self, .texto)
        modelo = c.opcionalTolerante(ModeloUsadoTexto.self, .modelo)
        metricas = c.opcionalTolerante(MetricasTextoEstudio.self, .metricas)
        error = c.opcionalTolerante(ErrorTextoEstudio.self, .error)
    }
}

/// Parámetros básicos que viajan en la acción `generar`.
public struct ParametrosTextoEstudio: Encodable, Sendable, Equatable {
    public let temperatura: Double
    public let topP: Double
    public let maxTokens: Int

    public enum CodingKeys: String, CodingKey {
        case temperatura
        case topP = "top_p"
        case maxTokens = "max_tokens"
    }

    public init(temperatura: Double = 0.7, topP: Double = 0.95, maxTokens: Int = 512) {
        self.temperatura = temperatura
        self.topP = topP
        self.maxTokens = maxTokens
    }
}

/// Entrada del contrato. Los campos opcionales se omiten del JSON cuando son nulos:
/// el backend rechaza cualquier campo que no corresponda a la acción.
public struct EntradaTextoEstudio: Encodable, Sendable, Equatable {
    public let versionContrato: Int
    public let accion: String
    public let modelo: String?
    public let prompt: String?
    public let sistema: String?
    public let parametros: ParametrosTextoEstudio?
    /// Solo si el modelo ya está encendido y libre: ni lo enciende ni espera turno.
    public let soloEncendido: Bool?
    /// Encenderlo solo si cabe ya, sin apagar ningún otro.
    public let siCabe: Bool?

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case accion, modelo, prompt, sistema, parametros
        case soloEncendido = "solo_encendido"
        case siCabe = "si_cabe"
    }

    public static var estado: EntradaTextoEstudio {
        EntradaTextoEstudio(accion: "estado")
    }

    public static func encender(modelo: String, siCabe: Bool = false) -> EntradaTextoEstudio {
        EntradaTextoEstudio(accion: "encender", modelo: modelo, siCabe: siCabe ? true : nil)
    }

    public static func generar(modelo: String, prompt: String, sistema: String? = nil,
                               parametros: ParametrosTextoEstudio, soloEncendido: Bool = false) -> EntradaTextoEstudio {
        EntradaTextoEstudio(accion: "generar", modelo: modelo, prompt: prompt,
                            sistema: sistema, parametros: parametros, soloEncendido: soloEncendido ? true : nil)
    }

    private init(accion: String, modelo: String? = nil, prompt: String? = nil,
                 sistema: String? = nil, parametros: ParametrosTextoEstudio? = nil, soloEncendido: Bool? = nil,
                 siCabe: Bool? = nil) {
        versionContrato = 1
        self.accion = accion
        self.modelo = modelo
        self.prompt = prompt
        self.sistema = sistema
        self.parametros = parametros
        self.soloEncendido = soloEncendido
        self.siCabe = siCabe
    }

    public func encode(to codificador: any Encoder) throws {
        var c = codificador.container(keyedBy: CodingKeys.self)
        try c.encode(versionContrato, forKey: .versionContrato)
        try c.encode(accion, forKey: .accion)
        try c.encodeIfPresent(modelo, forKey: .modelo)
        try c.encodeIfPresent(prompt, forKey: .prompt)
        try c.encodeIfPresent(sistema, forKey: .sistema)
        try c.encodeIfPresent(parametros, forKey: .parametros)
        try c.encodeIfPresent(soloEncendido, forKey: .soloEncendido)
        try c.encodeIfPresent(siCabe, forKey: .siCabe)
    }
}

/// Lectura tolerante de campos: un ausente o de tipo inesperado toma el valor por omisión de
/// quien llama, igual que antes al envolver cada lectura en un intento opcional.
private extension KeyedDecodingContainer {
    func valorTolerante<T: Decodable>(_ tipo: T.Type, _ clave: Key) -> T? {
        do {
            return try decode(tipo, forKey: clave)
        } catch {
            return nil
        }
    }

    func opcionalTolerante<T: Decodable>(_ tipo: T.Type, _ clave: Key) -> T? {
        do {
            return try decodeIfPresent(tipo, forKey: clave)
        } catch {
            return nil
        }
    }
}
