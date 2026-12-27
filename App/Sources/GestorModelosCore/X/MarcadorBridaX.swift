//
//  MarcadorBridaX.swift — marcador de Brida sobre un elemento guardado: etiquetas y dos estados independientes
//
//  El marcador vive dentro de su elemento (`ElementoX.marcador`), sin almacén propio: la publicación
//  y lo que Brida hace con ella son la misma entidad. Sus dos estados avanzan por separado: investigar
//  una publicación no cambia si lo investigado se integra. Aquí solo se fijan los valores y su forma;
//  los cambia el analizador de guardados.
//

import Foundation

/// Estado de la investigación de lo que dice la publicación.
public enum EstadoInvestigacion: String, Codable, CaseIterable, Sendable {
    case pendiente
    case enCurso = "en_curso"
    case completa
    case parcial
    case error
    case descartada
}

/// Estado de la integración en Brida de lo investigado. Solo avanza con un plan que firma el usuario.
public enum EstadoIntegracion: String, Codable, CaseIterable, Sendable {
    case noPropuesta = "no_propuesta"
    case propuesta
    case requiereFirma = "requiere_firma"
    case aprobada
    case descargando
    case instalando
    case humo
    case lista
    case rollback
    case fallida
    case incompatible
    case rechazada
}

/// Marcador de un elemento: etiquetas propias, los dos estados y las entidades detectadas en la
/// publicación. Las fuentes viajan dentro de cada entidad.
public struct MarcadorBridaX: Codable, Equatable, Sendable {
    public static let maximoEtiquetas = 20
    public static let maximoLongitudEtiqueta = 40
    public static let maximoResumen = 300
    public static let maximoNota = 4_000

    public var etiquetas: [String]
    public var creado: Date
    public var actualizado: Date
    public var investigacion: EstadoInvestigacion = .pendiente
    public var integracion: EstadoIntegracion = .noPropuesta
    /// Entidades detectadas en la publicación. Vacía hasta que el extractor propone entidades;
    /// se valida como cualquier dato externo al leer o escribir.
    public var entidades: [EntidadX] = []
    /// De qué trata. `nil` si todavía no se ha mirado.
    public var tema: TemaX?
    /// Lo que cuenta, en una o dos frases. Lo escribe el modelo local a partir de la publicación.
    public var resumen: String?
    /// Cuántas veces seguidas el modelo no dio una respuesta que sirva.
    public var intentos = 0
    /// Falta comprobar en su fuente algo de lo que enlaza la publicación.
    public var sinComprobar = false
    /// Lo que la persona apunta sobre la publicación.
    public var nota: String?
    /// La persona la ha destacado.
    public var favorita = false
    /// Las etiquetas las ha decidido alguien: volver a leer la publicación no las cambia.
    public var etiquetasDePersona = false

    public init(
        etiquetas: [String],
        creado: Date,
        actualizado: Date,
        investigacion: EstadoInvestigacion = .pendiente,
        integracion: EstadoIntegracion = .noPropuesta,
        entidades: [EntidadX] = [],
        tema: TemaX? = nil,
        resumen: String? = nil,
        intentos: Int = 0,
        sinComprobar: Bool = false,
        nota: String? = nil
    ) {
        self.etiquetas = etiquetas
        self.creado = creado
        self.actualizado = actualizado
        self.investigacion = investigacion
        self.integracion = integracion
        self.entidades = entidades
        self.tema = tema
        self.resumen = resumen
        self.intentos = intentos
        self.sinComprobar = sinComprobar
        self.nota = nota
    }

    private enum CodingKeys: String, CodingKey {
        case etiquetas, creado, actualizado, investigacion, integracion, entidades
        case tema, resumen, intentos, sinComprobar, nota, favorita, etiquetasDePersona
    }

    /// Lee también los archivos anteriores a la versión 5, que no traían las entidades o el análisis: esos
    /// campos son opcionales y los demás siguen siendo obligatorios.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        etiquetas = try container.decode([String].self, forKey: .etiquetas)
        creado = try container.decode(Date.self, forKey: .creado)
        actualizado = try container.decode(Date.self, forKey: .actualizado)
        investigacion = try container.decode(EstadoInvestigacion.self, forKey: .investigacion)
        integracion = try container.decode(EstadoIntegracion.self, forKey: .integracion)
        entidades = try container.decodeIfPresent([EntidadX].self, forKey: .entidades) ?? []
        tema = try container.decodeIfPresent(TemaX.self, forKey: .tema)
        resumen = try container.decodeIfPresent(String.self, forKey: .resumen)
        intentos = try container.decodeIfPresent(Int.self, forKey: .intentos) ?? 0
        sinComprobar = try container.decodeIfPresent(Bool.self, forKey: .sinComprobar) ?? false
        nota = try container.decodeIfPresent(String.self, forKey: .nota)
        favorita = try container.decodeIfPresent(Bool.self, forKey: .favorita) ?? false
        etiquetasDePersona = try container.decodeIfPresent(Bool.self, forKey: .etiquetasDePersona) ?? false
    }

    /// Escribe el análisis solo cuando lo hay: sin él, el archivo lo sigue entendiendo una Brida anterior.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(etiquetas, forKey: .etiquetas)
        try container.encode(creado, forKey: .creado)
        try container.encode(actualizado, forKey: .actualizado)
        try container.encode(investigacion, forKey: .investigacion)
        try container.encode(integracion, forKey: .integracion)
        try container.encode(entidades, forKey: .entidades)
        try container.encodeIfPresent(tema, forKey: .tema)
        try container.encodeIfPresent(resumen, forKey: .resumen)
        if intentos > 0 { try container.encode(intentos, forKey: .intentos) }
        if sinComprobar { try container.encode(sinComprobar, forKey: .sinComprobar) }
        try container.encodeIfPresent(nota, forKey: .nota)
        if favorita { try container.encode(favorita, forKey: .favorita) }
        if etiquetasDePersona { try container.encode(etiquetasDePersona, forKey: .etiquetasDePersona) }
    }

    /// Lo que una Brida anterior no sabría leer sin perderlo.
    var tieneAnalisis: Bool {
        tema != nil || resumen != nil || intentos > 0 || sinComprobar || entidades.contains { $0.tipo == .lora }
    }

    /// El marcador de una publicación recién llegada.
    public static func nuevo(ahora: Date) -> MarcadorBridaX {
        MarcadorBridaX(etiquetas: [], creado: ahora, actualizado: ahora)
    }

    /// Vuelve a quedar por analizar, porque la publicación trae algo que antes no estaba. Lo ya sabido se
    /// conserva a la vista hasta entonces.
    func porAnalizar(ahora: Date) -> MarcadorBridaX {
        guard investigacion != .descartada else { return self }
        var nuevo = self
        nuevo.investigacion = .pendiente
        nuevo.intentos = 0
        nuevo.actualizado = ahora
        return nuevo
    }

    /// Un solo marcador para varias publicaciones que pasan a ser un hilo, o `nil` si dos de ellas se están
    /// integrando de forma distinta: eso solo lo resuelve la persona.
    static func unido(_ marcadores: [MarcadorBridaX]) -> MarcadorBridaX? {
        guard var unido = marcadores.first else { return nil }
        for otro in marcadores.dropFirst() where otro != unido {
            guard unido.integracion == .noPropuesta || otro.integracion == .noPropuesta
                || unido.integracion == otro.integracion else { return nil }
            if unido.integracion == .noPropuesta { unido.integracion = otro.integracion }
            unido.etiquetas = etiquetasLimpias(unido.etiquetas + otro.etiquetas)
            unido.favorita = unido.favorita || otro.favorita
            unido.etiquetasDePersona = unido.etiquetasDePersona || otro.etiquetasDePersona
            unido.entidades += otro.entidades.filter { nueva in
                !unido.entidades.contains { $0.clave == nueva.clave }
            }
            unido.creado = min(unido.creado, otro.creado)
            unido.actualizado = max(unido.actualizado, otro.actualizado)
            unido.tema = unido.tema ?? otro.tema
            unido.resumen = unido.resumen ?? otro.resumen
            unido.sinComprobar = unido.sinComprobar || otro.sinComprobar
            let notas = [unido.nota, otro.nota].compactMap(\.self)
            unido.nota = notas.isEmpty ? nil : String(Set(notas).count == 1 ? notas[0] : notas.joined(separator: "\n\n")).recortadaComoNota
        }
        unido.etiquetas = Array(unido.etiquetas.prefix(maximoEtiquetas))
        unido.entidades = Array(unido.entidades.prefix(EntidadX.maximoEntidades))
        return unido
    }

    /// Las que valen de una lista escrita por alguien: sin almohadilla, sin repetir aunque cambien las mayúsculas o las tildes, y las que caben.
    public static func etiquetasLimpias(_ escritas: [String]) -> [String] {
        var vistas = Set<String>()
        return escritas.compactMap { escrita -> String? in
            let limpia = TextoAjenoX.limpio(escrita).trimmingCharacters(in: CharacterSet(charactersIn: "#").union(.whitespaces))
            let cabe = String(limpia.prefix(maximoLongitudEtiqueta)).trimmingCharacters(in: .whitespaces)
            let clave = TextoAjenoX.clave(cabe)
            return !clave.isEmpty && vistas.insert(clave).inserted ? cabe : nil
        }.prefix(maximoEtiquetas).map(\.self)
    }

    /// Etiquetas ya recortadas, no vacías, sin caracteres de control, únicas y dentro de los límites.
    /// Un marcador que no cumple esto no se escribe ni se acepta de una copia de seguridad.
    public var esValido: Bool {
        guard entidades.count <= EntidadX.maximoEntidades, entidades.allSatisfy(\.esValido) else {
            return false
        }
        guard intentos >= 0, resumen.map({ !$0.isEmpty && $0.count <= Self.maximoResumen && $0 == TextoAjenoX.limpio($0) }) ?? true else {
            return false
        }
        guard nota.map({ $0 == $0.recortadaComoNota && !$0.isEmpty }) ?? true else { return false }
        guard etiquetas.count <= Self.maximoEtiquetas, Set(etiquetas).count == etiquetas.count else {
            return false
        }
        return etiquetas.allSatisfy { etiqueta in
            let recortada = etiqueta.trimmingCharacters(in: .whitespacesAndNewlines)
            return recortada == etiqueta
                && !recortada.isEmpty
                && recortada.count <= Self.maximoLongitudEtiqueta
                && !recortada.unicodeScalars.contains { $0.value < 0x20 }
        }
    }
}

extension String {
    /// Sin espacios alrededor ni caracteres que no se ven, y sin pasar de lo que cabe en una nota. Conserva los saltos de línea.
    public var recortadaComoNota: String {
        let visibles = unicodeScalars.filter { $0 == "\n" || $0 == "\t" || $0.properties.generalCategory != .control }
        return String(String(String.UnicodeScalarView(visibles)).trimmingCharacters(in: .whitespacesAndNewlines).prefix(MarcadorBridaX.maximoNota))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
