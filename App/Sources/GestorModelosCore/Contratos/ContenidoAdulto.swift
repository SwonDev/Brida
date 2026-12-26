//
//  ContenidoAdulto.swift — política común de contenido adulto
//
//  Brida no aplica un filtro SFW. Solo hay dos exclusiones fijas y se aplican
//  únicamente cuando la fuente las declara de forma explícita:
//    · `minor`: el elemento está marcado como menor.
//    · `poi` + `nsfw`: contenido sexual de una persona real.
//  `Blocked` (nivel 32 de Civitai) NO es una tercera regla de Brida: si la
//  fuente no lo devuelve, se informa como límite del proveedor.
//  Sin marcas no se infiere nada: el elemento se muestra.
//

import Foundation

/// Marcas que publica la fuente (`marcas` en `generar`; tolerante en
/// `explorar`).
public struct MarcasContenido: Codable, Sendable, Equatable {
    public let minor: Bool?
    public let poi: Bool?
    public let nsfw: Bool?

    public init(minor: Bool? = nil, poi: Bool? = nil, nsfw: Bool? = nil) {
        self.minor = minor
        self.poi = poi
        self.nsfw = nsfw
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        minor = try? c.decodeIfPresent(Bool.self, forKey: .minor)
        poi = try? c.decodeIfPresent(Bool.self, forKey: .poi)
        nsfw = try? c.decodeIfPresent(Bool.self, forKey: .nsfw)
    }

    private enum CodingKeys: String, CodingKey { case minor, poi, nsfw }
}

/// Las dos únicas exclusiones fijadas por el usuario.
public enum ExclusionContenido: String, Sendable, Equatable, CaseIterable {
    case menor
    case personaRealSexual
}

/// Política pura: decide visibilidad y redacta el motivo, sin red ni estado.
public enum PoliticaContenidoAdulto {
    /// Texto único para la nota de límite de fuente.
    public static var notaLimiteFuente: String { TextosZona02e.t("core.contenido-adulto.fuente-no-publica-etiquetas-exclusion-minor") }

    /// `nil` si el elemento se muestra; la exclusión concreta si se oculta.
    /// Nunca deduce por nombre, extensión ni etiquetas libres.
    public static func exclusion(_ marcas: MarcasContenido?) -> ExclusionContenido? {
        guard let marcas else { return nil }
        if marcas.minor == true { return .menor }
        if marcas.poi == true && marcas.nsfw == true { return .personaRealSexual }
        return nil
    }

    public static func visible(_ marcas: MarcasContenido?) -> Bool { exclusion(marcas) == nil }

    /// Motivo legible y accesible de una exclusión.
    public static func motivo(_ exclusion: ExclusionContenido) -> String {
        switch exclusion {
        case .menor:
            TextosZona02e.t("core.contenido-adulto.oculto-elemento-esta-marcado-como-menor")
        case .personaRealSexual:
            TextosZona02e.t("core.contenido-adulto.oculto-contenido-sexual-persona-real-poi")
        }
    }

    /// `Blocked` se informa como límite del proveedor, no como regla de Brida.
    public static var notaBlocked: String { TextosZona02e.t("core.contenido-adulto.si-proveedor-retira-resultado-blocked-es") }

    /// Filtra una lista conservando el orden y descartando solo las dos exclusiones.
    public static func visibles<Elemento>(
        _ elementos: [Elemento], marcas: (Elemento) -> MarcasContenido?
    ) -> [Elemento] {
        elementos.filter { visible(marcas($0)) }
    }

    /// Recuento que debe coincidir con la lista presentada: solo los visibles.
    public static func recuento<Elemento>(
        _ elementos: [Elemento], marcas: (Elemento) -> MarcasContenido?
    ) -> (visibles: Int, excluidos: Int) {
        var visibles = 0
        for elemento in elementos where visible(marcas(elemento)) { visibles += 1 }
        return (visibles, elementos.count - visibles)
    }
}

extension ItemCatalogo {
    /// Exclusión aplicable según las marcas que publicó la fuente; `nil` si se muestra.
    public var exclusionContenido: ExclusionContenido? { PoliticaContenidoAdulto.exclusion(marcas) }

    /// Visible: ninguna de las dos exclusiones fijas coincide.
    public var contenidoVisible: Bool { exclusionContenido == nil }

    /// Motivo para la ficha cuando el elemento está excluido; `nil` si no lo está.
    public var motivoExclusionContenido: String? {
        exclusionContenido.map(PoliticaContenidoAdulto.motivo)
    }
}

extension RecursoGenerar {
    /// Exclusión aplicable según las marcas que publicó la fuente; `nil` si se muestra.
    public var exclusionContenido: ExclusionContenido? { PoliticaContenidoAdulto.exclusion(marcas) }

    /// Visible: ninguna de las dos exclusiones fijas coincide.
    public var contenidoVisible: Bool { exclusionContenido == nil }
}
