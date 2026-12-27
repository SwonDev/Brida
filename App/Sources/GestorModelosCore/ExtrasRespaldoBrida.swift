//
//  ExtrasRespaldoBrida.swift — lo que la copia de seguridad v4 añade a las conversaciones
//
//  Va en bloques opcionales. Sin bloque, la copia es anterior y no sabe nada de esto: al restaurar se conserva lo que
//  hubiera. Con bloque, lo que falta es que no lo tenía. Así las copias v2 y v3 conservan también su huella SHA-256, que
//  se recalcula sobre los campos que traen.
//

import Foundation

/// Lo que una conversación tiene además de su historial de texto.
public struct ExtrasConversacionRespaldo: Codable, Sendable, Equatable {
    public var etiquetas: [String]
    public var comparacion: ComparacionRespaldo?
    public var ajustes: AjustesChatRespaldo?
    public var ramaDe: UUID?
    public var personaID: UUID?
    public var memoriaActiva: Bool

    public init(etiquetas: [String], comparacion: ComparacionRespaldo?, ajustes: AjustesChatRespaldo?, ramaDe: UUID?,
                personaID: UUID?, memoriaActiva: Bool) {
        self.etiquetas = etiquetas
        self.comparacion = comparacion
        self.ajustes = ajustes
        self.ramaDe = ramaDe
        self.personaID = personaID
        self.memoriaActiva = memoriaActiva
    }
}

/// Lo que un mensaje tiene además de su texto.
public struct ExtrasMensajeRespaldo: Codable, Sendable, Equatable {
    public var documentos: [DocumentoMensajeRespaldo]
    /// El mensaje lo mandó el chat, no la persona: el modelo lo necesita y no se enseña.
    public var interno: Bool?
    public var consultaInternet: String?
    public var metricas: MetricasRespuestaVLM?
    /// En el orden de `imagenes`.
    public var idsImagenes: [UUID]
    /// Se pidió de viva voz.
    public var dicho: Bool?
    /// Ausente en las copias anteriores y en lo que no usó herramientas.
    public var pasos: PasosRespuesta?
    /// El modelo que escribió la respuesta. Ausente en las copias anteriores.
    public var modelo: String?
    /// Lo que había antes de editar o de regenerar. Ausente en las copias anteriores.
    public var versiones: VersionesMensajeRespaldo?

    public init(documentos: [DocumentoMensajeRespaldo], interno: Bool?, consultaInternet: String?,
                metricas: MetricasRespuestaVLM?, idsImagenes: [UUID], pasos: PasosRespuesta? = nil, dicho: Bool? = nil,
                modelo: String? = nil, versiones: VersionesMensajeRespaldo? = nil) {
        self.documentos = documentos
        self.interno = interno
        self.consultaInternet = consultaInternet
        self.metricas = metricas
        self.idsImagenes = idsImagenes
        self.dicho = dicho
        self.pasos = pasos
        self.modelo = modelo
        self.versiones = versiones
    }
}

public struct VersionesMensajeRespaldo: Codable, Sendable, Equatable {
    public var otras: [[MensajeConversacionRespaldo]]
    public var actual: Int

    public init(otras: [[MensajeConversacionRespaldo]], actual: Int) {
        self.otras = otras
        self.actual = actual
    }
}

/// El texto que Brida leyó de un documento adjunto. El archivo original no viaja, ni su ruta.
public struct DocumentoMensajeRespaldo: Codable, Sendable, Equatable {
    public var id: UUID
    public var nombre: String
    public var tipo: String
    public var contenido: String
    /// Es el mensaje de la persona, que no cabía en el suyo. Ausente en los adjuntos y en las copias anteriores.
    public var esMensaje: Bool?

    public init(id: UUID, nombre: String, tipo: String, contenido: String, esMensaje: Bool? = nil) {
        self.id = id
        self.nombre = nombre
        self.tipo = tipo
        self.contenido = contenido
        self.esMensaje = esMensaje
    }
}

/// Una imagen pegada en el chat, entera: en el otro Mac no hay ningún archivo del que volver a cogerla.
public struct ImagenPegadaRespaldo: Codable, Sendable, Equatable {
    /// La de la imagen en su mensaje.
    public var id: UUID
    public var datos: Data

    public init(id: UUID, datos: Data) {
        self.id = id
        self.datos = datos
    }

    /// Lo que se lleva entre todas. En el archivo ocupan un tercio más.
    public static let maximoEntreTodas = 64 * 1024 * 1024
    static let maximoCuantas = 10_000
}

public struct AjustesChatRespaldo: Codable, Sendable, Equatable {
    public var instrucciones: String
    public var temperatura: Double
    public var topP: Double
    public var maxTokens: Int

    public init(instrucciones: String, temperatura: Double, topP: Double, maxTokens: Int) {
        self.instrucciones = instrucciones
        self.temperatura = temperatura
        self.topP = topP
        self.maxTokens = maxTokens
    }
}

public struct ComparacionRespaldo: Codable, Sendable, Equatable {
    public var prompt: String
    public var columnas: [ColumnaComparacionRespaldo]

    public init(prompt: String, columnas: [ColumnaComparacionRespaldo]) {
        self.prompt = prompt
        self.columnas = columnas
    }
}

public struct ColumnaComparacionRespaldo: Codable, Sendable, Equatable {
    public var id: UUID
    public var modeloId: String
    public var perfilClave: String
    public var perfilTitulo: String
    public var texto: String
    public var razonamiento: String?
    public var detenida: Bool
    public var truncada: Bool
    public var error: String?
    public var metricas: MetricasRespuestaVLM?
    public var voto: String
    public var nota: String

    public init(id: UUID, modeloId: String, perfilClave: String, perfilTitulo: String, texto: String, razonamiento: String?,
                detenida: Bool, truncada: Bool, error: String?, metricas: MetricasRespuestaVLM?, voto: String, nota: String) {
        self.id = id
        self.modeloId = modeloId
        self.perfilClave = perfilClave
        self.perfilTitulo = perfilTitulo
        self.texto = texto
        self.razonamiento = razonamiento
        self.detenida = detenida
        self.truncada = truncada
        self.error = error
        self.metricas = metricas
        self.voto = voto
        self.nota = nota
    }
}

/// Claves de acceso dentro de textos que sí viajan: un token pegado en un chat, un `.env` adjunto.
///
/// Solo formatos inequívocos. Un redactor más amplio, como el de los diagnósticos, borraría rutas y cualquier `token=…`, y
/// estropearía el código de una conversación.
public enum ClavesEnRespaldo {
    /// Lo que queda en su sitio. Sin palabras: la copia puede abrirse en otro idioma.
    public static let marca = "••••••••"

    /// Cómo empieza cada una y qué la sigue.
    private static let formatos = [
        ("hf_", "[A-Za-z0-9]{30,}"),
        ("sk-", "(?:(?:proj|ant|or|svcacct|admin)-[A-Za-z0-9_-]{20,}|[A-Za-z0-9]{32,})"),
        ("ghp_", "[A-Za-z0-9]{36,}"), ("gho_", "[A-Za-z0-9]{36,}"), ("ghu_", "[A-Za-z0-9]{36,}"),
        ("ghs_", "[A-Za-z0-9]{36,}"), ("ghr_", "[A-Za-z0-9]{36,}"),
        ("github_pat_", "[A-Za-z0-9_]{36,}"),
        ("glpat-", "[A-Za-z0-9_-]{20,}"),
        ("xox", "[baprs]-[A-Za-z0-9-]{20,}"), ("xapp-", "[A-Za-z0-9-]{20,}"),
        ("AKIA", "[0-9A-Z]{16}(?![0-9A-Za-z])"), ("ASIA", "[0-9A-Z]{16}(?![0-9A-Za-z])"),
        ("AIza", "[A-Za-z0-9_-]{35}"),
        ("gsk_", "[A-Za-z0-9]{40,}"), ("xai-", "[A-Za-z0-9]{40,}"), ("pplx-", "[A-Za-z0-9]{40,}"),
        ("nvapi-", "[A-Za-z0-9_-]{40,}"),
        ("r8_", "[A-Za-z0-9]{36,}"), ("npm_", "[A-Za-z0-9]{36,}"),
        ("sk_live_", "[A-Za-z0-9]{20,}"), ("rk_live_", "[A-Za-z0-9]{20,}"),
        ("eyJ", #"[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{20,}"#),
    ]
    /// Se busca en el JSON ya escrito, donde un salto de línea es `\n`: esa «n» no es parte de la palabra de detrás.
    private static let comienzo = #"(?:(?<![A-Za-z0-9_])|(?<=\\[nrtbf])|(?<=\\u[0-9A-Fa-f]{4}))"#
    /// Si el texto se cortó antes del final de la clave, van sus líneas.
    private static let comienzoPrivada = "-----BEGIN "
    private static let privada = comienzoPrivada + #"[A-Z ]*PRIVATE KEY(?: BLOCK)?-----(?:[^"]*?-----END [A-Z ]*PRIVATE KEY(?: BLOCK)?-----"#
        + #"|(?:(?:\\[nrt])*+(?:[A-Za-z0-9+=]|\\/){40,}+)++)"#

    /// El valor con las claves tapadas y cuántas había. Recorre su JSON, así que alcanza también a los campos que se añadan.
    public static func tapadas<Valor: Codable>(en valor: Valor) throws -> (valor: Valor, cuantas: Int) {
        let datos = try ExportadorBrida.codificadorCanonico().encode(valor)
        let tramos = tramosSospechosos(en: datos)
        guard !tramos.isEmpty else { return (valor, 0) }
        let expresion = try NSRegularExpression(
            pattern: comienzo + "(?:" + formatos.map { $0.0 + $0.1 }.joined(separator: "|") + ")|" + privada)
        var tapado = Data(capacity: datos.count)
        var copiado = 0, cuantas = 0
        for tramo in tramos {
            let texto = NSMutableString(string: String(decoding: datos[tramo], as: UTF8.self))
            let halladas = expresion.replaceMatches(in: texto, range: NSRange(location: 0, length: texto.length), withTemplate: marca)
            guard halladas > 0 else { continue }
            cuantas += halladas
            tapado.append(datos[copiado..<tramo.lowerBound])
            tapado.append(Data((texto as String).utf8))
            copiado = tramo.upperBound
        }
        guard cuantas > 0 else { return (valor, 0) }
        tapado.append(datos[copiado...])
        return (try ExportadorBrida.decodificadorCanonico().decode(Valor.self, from: tapado), cuantas)
    }

    /// Los trozos entre comillas donde hay algún comienzo de clave. Ninguna clave lleva comillas, así que ninguna queda
    /// partida ni sale de su cadena, y una copia de cientos de MB no pasa entera por la expresión.
    private static func tramosSospechosos(en datos: Data) -> [Range<Int>] {
        datos.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return [] }
            var posiciones: [Int] = []
            for comienzo in formatos.map(\.0) + [comienzoPrivada] {
                var desde = 0
                while let hallado = memmem(base + desde, bytes.count - desde, comienzo, comienzo.utf8.count) {
                    posiciones.append(base.distance(to: UnsafeRawPointer(hallado)))
                    desde = (posiciones.last ?? 0) + 1
                }
            }
            let comilla = UInt8(ascii: "\"")
            var tramos: [Range<Int>] = []
            for posicion in posiciones.sorted() where posicion >= tramos.last?.upperBound ?? 0 {
                var inicio = posicion
                while inicio > 0, bytes[inicio - 1] != comilla { inicio -= 1 }
                let fin = memchr(base + posicion, Int32(comilla), bytes.count - posicion).map { base.distance(to: UnsafeRawPointer($0)) }
                tramos.append(inicio..<(fin ?? bytes.count))
            }
            return tramos
        }
    }

    /// Si la copia es lo que hay aquí con las claves tapadas: entonces se conserva lo de aquí, que las tiene enteras.
    public static func esLoMismo<Valor: Codable & Equatable>(_ copia: Valor, que local: Valor) throws -> Bool {
        let datos = try ExportadorBrida.codificadorCanonico().encode(copia)
        guard String(decoding: datos, as: UTF8.self).contains(marca) else { return false }
        return try tapadas(en: local).valor == copia
    }
}
