//
//  EntidadX.swift — ficha de entidades tipada de lo que una publicación de X describe
//
//  Cada entidad detectada lleva su tipo, identidad canónica, fuentes, evidencia y ficha investigada.
//  La entrada es dato no confiable: los textos se conservan como datos y nunca se interpretan como
//  acción, ruta o instrucción. La ausencia se expresa como `nil` o «desconocido»; nada se inventa.
//

import Foundation

/// Qué clase de cosa describe la entidad detectada en la publicación.
public enum TipoEntidadX: String, Codable, CaseIterable, Sendable {
    case modelo
    case motor
    case lora
    case herramienta
    case tecnica
}

/// Por qué una entidad no se guarda ni se lee del disco, con el campo culpable.
public enum ErrorFichaX: Error, Equatable, Sendable {
    case valorVacio(String)
    case urlNoSegura(String)
    case identidadInvalida(String)
    case evidenciaAusente
    case limiteExcedido(String)
    case valorFueraRango(String)
}

/// Soporte declarado de un backend de inferencia en Apple Silicon.
public enum SoporteBackendX: String, Codable, CaseIterable, Sendable {
    case si
    case no
    case desconocido
}

/// Si lo investigado sigue vigente, quedó desfasado, o no se sabe.
public enum EstadoVigenciaX: String, Codable, CaseIterable, Sendable {
    case actual
    case desfasado
    case incierto
}

/// Una frase exacta que sostiene lo detectado, y la URL de donde se tomó.
public struct EvidenciaX: Codable, Equatable, Sendable {
    public var texto: String
    public var url: String

    public init(texto: String, url: String) {
        self.texto = texto
        self.url = url
    }
}

/// Un dato investigado con el instante, su valor y su fuente. Ausente equivale a desconocido.
public struct DatoInvestigadoX: Codable, Equatable, Sendable {
    public var instante: String
    public var valor: String?
    public var fuente: String?

    public init(instante: String, valor: String? = nil, fuente: String? = nil) {
        self.instante = instante
        self.valor = valor
        self.fuente = fuente
    }
}

/// El tamaño en bytes de lo investigado; `nil` cuando se desconoce.
public struct DatoBytesX: Codable, Equatable, Sendable {
    public var valor: Int?
    public var fuente: String?

    public init(valor: Int? = nil, fuente: String? = nil) {
        self.valor = valor
        self.fuente = fuente
    }
}

/// Compatibilidad declarada con los dos backends de Apple Silicon.
public struct SoporteAppleSiliconX: Codable, Equatable, Sendable {
    public var mlx: SoporteBackendX
    public var llamaCpp: SoporteBackendX

    public init(mlx: SoporteBackendX = .desconocido, llamaCpp: SoporteBackendX = .desconocido) {
        self.mlx = mlx
        self.llamaCpp = llamaCpp
    }
}

/// Vigencia de lo investigado y la evidencia que la sostiene.
public struct VigenciaInvestigadaX: Codable, Equatable, Sendable {
    public var estado: EstadoVigenciaX
    public var evidencia: [EvidenciaX]

    public init(estado: EstadoVigenciaX = .incierto, evidencia: [EvidenciaX] = []) {
        self.estado = estado
        self.evidencia = evidencia
    }
}

/// La ficha investigada de una entidad: cada dato con su valor y su fuente.
public struct FichaInvestigadaX: Codable, Equatable, Sendable {
    public var repositorio: DatoInvestigadoX
    public var licenciaSpdx: DatoInvestigadoX
    public var bytes: DatoBytesX
    public var requisitos: [String]
    public var appleSilicon: SoporteAppleSiliconX
    public var vigencia: VigenciaInvestigadaX
    /// Lo que un repositorio de GitHub dice de sí mismo.
    public var descripcion: String?
    public var estrellas: Int?
    public var lenguaje: String?

    public init(
        repositorio: DatoInvestigadoX,
        licenciaSpdx: DatoInvestigadoX,
        bytes: DatoBytesX = DatoBytesX(),
        requisitos: [String] = [],
        appleSilicon: SoporteAppleSiliconX = SoporteAppleSiliconX(),
        vigencia: VigenciaInvestigadaX = VigenciaInvestigadaX()
    ) {
        self.repositorio = repositorio
        self.licenciaSpdx = licenciaSpdx
        self.bytes = bytes
        self.requisitos = requisitos
        self.appleSilicon = appleSilicon
        self.vigencia = vigencia
    }
}

/// Una entidad detectada: identidad canónica, fuentes, evidencia e investigación.
public struct EntidadX: Codable, Equatable, Sendable {
    /// Límites del contrato de ficha: un array o texto sobre límite se rechaza.
    public static let maximoEntidades = 20
    public static let maximoNombre = 200
    public static let maximoCanonicalId = 128
    public static let maximoUrlsFuente = 8
    public static let maximoEvidencia = 20
    public static let maximoTextoEvidencia = 2_000
    public static let maximoUrl = 2_048
    public static let maximoRequisitos = 32
    public static let maximoRequisito = 200
    public static let maximoLicencia = 64
    public static let maximoDescripcion = 400
    public static let maximoLenguaje = 40

    public var tipo: TipoEntidadX
    public var nombre: String
    public var canonicalId: String
    public var urlsFuente: [String]
    public var evidencia: [EvidenciaX]
    public var confianza: Double
    public var investigacion: FichaInvestigadaX

    public init(
        tipo: TipoEntidadX,
        nombre: String,
        canonicalId: String,
        urlsFuente: [String],
        evidencia: [EvidenciaX],
        confianza: Double,
        investigacion: FichaInvestigadaX
    ) {
        self.tipo = tipo
        self.nombre = nombre
        self.canonicalId = canonicalId
        self.urlsFuente = urlsFuente
        self.evidencia = evidencia
        self.confianza = confianza
        self.investigacion = investigacion
    }

    /// La publicación enlaza su repositorio, su ficha o su artículo; sin enlace solo se conoce su nombre.
    public var enlazada: Bool { !urlsFuente.isEmpty }

    /// Lo que la distingue: su enlace. El mismo nombre en Hugging Face y en GitHub son dos cosas.
    public var clave: String { (urlsFuente.first ?? canonicalId).lowercased() }

    /// El sitio que la publica.
    public var sitio: String? { urlsFuente.first.flatMap(URL.init(string:))?.host }

    /// Lo que puede ser según el sitio que enlaza: en Hugging Face y Civitai se publican modelos; en GitHub, programas.
    /// Sin enlace puede ser cualquier cosa.
    public var posibles: [TipoEntidadX] {
        switch urlsFuente.first.flatMap(URL.init(string:)).flatMap(ExtractoraX.referencia)?.tipo {
        case .modelo, .lora: [.modelo, .lora]
        case .herramienta, .motor: [.herramienta, .motor]
        case .tecnica: [.tecnica]
        case nil: TipoEntidadX.allCases
        }
    }

    /// Su fuente contestó y es lo que dice el enlace.
    public var comprobada: Bool { investigacion.repositorio.valor != nil }

    /// Invariantes de la entidad con su motivo, o `nil` si cumple todas. Las comprueban el extractor
    /// y el almacén al leer o escribir un marcador con entidades.
    public static func falla(_ entidad: EntidadX) -> ErrorFichaX? {
        guard !entidad.nombre.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .valorVacio("nombre")
        }
        guard entidad.nombre.count <= maximoNombre else { return .limiteExcedido("nombre") }
        guard !entidad.nombre.unicodeScalars.contains(where: { $0.value < 0x20 }) else {
            return .valorFueraRango("nombre")
        }
        guard esIdentidad(entidad.canonicalId) else { return .identidadInvalida(entidad.canonicalId) }
        guard entidad.urlsFuente.count <= maximoUrlsFuente else { return .limiteExcedido("urls_fuente") }
        for url in entidad.urlsFuente where !esUrlSegura(url) { return .urlNoSegura(url) }
        guard !entidad.evidencia.isEmpty else { return .evidenciaAusente }
        if let fallo = fallaEvidencias(entidad.evidencia, campo: "evidencia") { return fallo }
        guard (0...1).contains(entidad.confianza) else { return .valorFueraRango("confianza") }
        return fallaInvestigacion(entidad.investigacion)
    }

    public var esValido: Bool { Self.falla(self) == nil }

    /// URL segura para la ficha: HTTPS con host, dentro del límite. Rechaza esquemas peligrosos
    /// (`javascript:`, `data:`, `file:`…) porque exige `https`.
    static func esUrlSegura(_ texto: String) -> Bool {
        guard texto.count <= maximoUrl,
              let url = URL(string: texto),
              let esquema = url.scheme?.lowercased(), esquema == "https",
              let host = url.host, !host.isEmpty else { return false }
        return true
    }

    /// Identidad opaca por segmentos: sin esquema, traversal, control ni metacaracteres.
    static func esIdentidad(_ texto: String) -> Bool {
        guard (1...maximoCanonicalId).contains(texto.count), !texto.contains(":") else { return false }
        let segmentos = texto.split(separator: "/", omittingEmptySubsequences: false)
        guard segmentos.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return false }
        return texto.unicodeScalars.allSatisfy { escalar in
            (48...57).contains(escalar.value) || (65...90).contains(escalar.value) ||
                (97...122).contains(escalar.value) || "._-/".unicodeScalars.contains(escalar)
        }
    }

    private static func esFuenteOpcional(_ fuente: String?) -> Bool {
        guard let fuente else { return true }
        return esUrlSegura(fuente)
    }

    private static func fallaEvidencias(_ evidencias: [EvidenciaX], campo: String) -> ErrorFichaX? {
        guard evidencias.count <= maximoEvidencia else { return .limiteExcedido(campo) }
        for evidencia in evidencias {
            guard !evidencia.texto.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .valorVacio("\(campo).texto")
            }
            guard evidencia.texto.count <= maximoTextoEvidencia else { return .limiteExcedido("\(campo).texto") }
            guard esUrlSegura(evidencia.url) else { return .urlNoSegura(evidencia.url) }
        }
        return nil
    }

    private static func fallaInvestigacion(_ ficha: FichaInvestigadaX) -> ErrorFichaX? {
        guard esInstanteISO8601(ficha.repositorio.instante),
              esInstanteISO8601(ficha.licenciaSpdx.instante) else {
            return .valorFueraRango("instante")
        }
        if let repositorio = ficha.repositorio.valor, !esIdentidad(repositorio) {
            return .identidadInvalida(repositorio)
        }
        if let licencia = ficha.licenciaSpdx.valor {
            guard !licencia.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .valorVacio("licencia_spdx")
            }
            guard licencia.count <= maximoLicencia else { return .limiteExcedido("licencia_spdx") }
        }
        if let bytes = ficha.bytes.valor, bytes < 0 { return .valorFueraRango("bytes") }
        if let descripcion = ficha.descripcion, descripcion.isEmpty || descripcion.count > maximoDescripcion {
            return .limiteExcedido("descripcion")
        }
        if let lenguaje = ficha.lenguaje, lenguaje.isEmpty || lenguaje.count > maximoLenguaje { return .limiteExcedido("lenguaje") }
        if let estrellas = ficha.estrellas, estrellas < 0 { return .valorFueraRango("estrellas") }
        guard esFuenteOpcional(ficha.repositorio.fuente), esFuenteOpcional(ficha.licenciaSpdx.fuente),
              esFuenteOpcional(ficha.bytes.fuente) else { return .urlNoSegura("fuente") }
        guard ficha.requisitos.count <= maximoRequisitos else { return .limiteExcedido("requisitos") }
        for requisito in ficha.requisitos {
            guard !requisito.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .valorVacio("requisitos")
            }
            guard requisito.count <= maximoRequisito else { return .limiteExcedido("requisitos") }
        }
        return fallaEvidencias(ficha.vigencia.evidencia, campo: "vigencia.evidencia")
    }

    /// Crear un formateador cuesta más que usarlo, y cada lectura del archivo comprueba dos instantes por entidad.
    /// `ISO8601DateFormatter` se puede usar desde varios hilos y aquí nadie lo cambia.
    private nonisolated(unsafe) static let formatosInstante: [ISO8601DateFormatter] = [
        [.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds],
    ].map { (opciones: ISO8601DateFormatter.Options) in
        let formato = ISO8601DateFormatter()
        formato.formatOptions = opciones
        return formato
    }

    static func esInstanteISO8601(_ texto: String) -> Bool {
        formatosInstante.contains { $0.date(from: texto) != nil }
    }
}
