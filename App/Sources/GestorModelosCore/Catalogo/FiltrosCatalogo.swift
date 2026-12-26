//
//  FiltrosCatalogo.swift — opciones cerradas de los exploradores
//

import Foundation

/// Filtros que la persona puede cambiar; las etiquetas libres de HF se validan
/// como tokens seguros antes de traducirse al contrato `explorar`.
public struct FiltrosExplorador: Sendable, Equatable {
    public var tarea: String?
    public var formato: String?
    public var cuantizacion: String?
    public var tamano: TamanoFiltro?
    public var licencia: String?
    public var cabeAhora: Bool?

    public var tipoCivitai: String?
    public var checkpoint: TipoCheckpoint?
    public var baseModel: String?
    public var permisosComerciales: [String]
    public var ordenCivitai: OrdenCivitai?
    /// Nil: lo popular de ahora. Un periodo elegido, también «Todo el tiempo», saca además lo antiguo.
    public var periodoCivitai: PeriodoCivitai?
    /// Preferencia «Contenido para adultos» de la galería de Civitai (desactivada por defecto).
    public var contenidoAdultos = false

    // Filtros y ordenación nativos de Hugging Face.
    /// Etiqueta de librería (`filter=<librería>`); se valida antes de enviarse.
    public var libreria: String?
    /// Etiquetas locales de HF: se pueden escribir y el constructor valida su sintaxis.
    public var apps: [String] = []
    public var ordenHF: OrdenHF?
    /// Idiomas HF: hasta cinco códigos ISO 639 minúsculos o el valor exclusivo `multilingual`.
    public var idiomasHF: [String] = []
    /// Preferencia del usuario: contenido para adultos en HF, activada por defecto.
    public var contenidoAdultosHF = true

    public init(
        tarea: String? = nil, formato: String? = nil, cuantizacion: String? = nil,
        tamano: TamanoFiltro? = nil, licencia: String? = nil, cabeAhora: Bool? = nil,
        tipoCivitai: String? = nil, checkpoint: TipoCheckpoint? = nil,
        baseModel: String? = nil, permisosComerciales: [String] = [],
        libreria: String? = nil, apps: [String] = [], ordenHF: OrdenHF? = nil,
        contenidoAdultosHF: Bool = true,
        ordenCivitai: OrdenCivitai? = .mostDownloaded,
        periodoCivitai: PeriodoCivitai? = nil,
        idiomasHF: [String] = []
    ) {
        self.tarea = tarea
        self.formato = formato
        self.cuantizacion = cuantizacion
        self.tamano = tamano
        self.licencia = licencia
        self.cabeAhora = cabeAhora
        self.tipoCivitai = tipoCivitai
        self.checkpoint = checkpoint
        self.baseModel = baseModel
        self.permisosComerciales = permisosComerciales
        self.ordenCivitai = ordenCivitai
        self.periodoCivitai = periodoCivitai
        self.libreria = libreria
        self.apps = apps
        self.ordenHF = ordenHF
        self.idiomasHF = idiomasHF
        self.contenidoAdultosHF = contenidoAdultosHF
    }
}

/// Ordenaciones que admite la API de Hugging Face, siempre con `direction: -1`.
public enum OrdenHF: String, Sendable, CaseIterable, Identifiable {
    case trendingScore, downloads, likes, createdAt, lastModified

    public var id: String { rawValue }

    /// Etiqueta visible en el Hub nativo.
    public var titulo: String {
        switch self {
        case .trendingScore: return FormatoNumeros.textoCatalogo("hf.orden.tendencias")
        case .downloads: return FormatoNumeros.textoCatalogo("hf.orden.descargas")
        case .likes: return FormatoNumeros.textoCatalogo("hf.orden.gustos")
        case .createdAt: return FormatoNumeros.textoCatalogo("hf.orden.creados")
        case .lastModified: return FormatoNumeros.textoCatalogo("hf.orden.actualizados")
        }
    }
}

/// Comparación entre el orden local y el de la API pública del Hub. El backend
/// y el Hub se capturan en el mismo minuto; esta función solo cruza los
/// identificadores para demostrar que el orden y los resultados coinciden, sin
/// tocar la red.
public enum ComparacionOrdenHF {
    /// Primeros N identificadores coincidentes y en el mismo orden.
    public static func coinciden(
        orden: OrdenHF, locales: [String], hub: [String], limite: Int = 10
    ) -> Bool {
        Array(locales.prefix(limite)) == Array(hub.prefix(limite))
    }
}

/// Ordenaciones de Civitai admitidas por el contrato.
public enum OrdenCivitai: String, Sendable, CaseIterable, Identifiable {
    case highestRated = "Highest Rated"
    case mostDownloaded = "Most Downloaded"
    case mostLiked = "Most Liked"
    case mostDiscussed = "Most Discussed"
    case mostCollected = "Most Collected"
    case mostImages = "Most Images"
    case newest = "Newest"
    case oldest = "Oldest"

    public var id: String { rawValue }
}

/// Periodos de popularidad de Civitai admitidos por el contrato.
public enum PeriodoCivitai: String, Sendable, CaseIterable, Identifiable {
    case allTime = "AllTime"
    case year = "Year"
    case month = "Month"
    case week = "Week"
    case day = "Day"

    public var id: String { rawValue }
}

/// El valor se guarda con los filtros de la persona y se exporta con sus ajustes: no se enseña ni se traduce.
public enum TamanoFiltro: String, Sendable, CaseIterable, Identifiable {
    case hasta8 = "Hasta 8 GiB"     // unidad-literal
    case hasta16 = "Hasta 16 GiB"   // unidad-literal
    case hasta32 = "Hasta 32 GiB"   // unidad-literal
    case mas32 = "Más de 32 GiB"    // unidad-literal

    public var id: String { rawValue }

    public func titulo(locale: Locale = IdiomaApp.localeActiva) -> String {
        let (clave, tope) = minimo.map { ("filtro.tamano.mas", $0) } ?? ("filtro.tamano.hasta", maximo ?? 0)
        return String(format: FormatoNumeros.textoCatalogo(clave, locale: locale), FormatoNumeros.bytes(tope, locale: locale))
    }

    var minimo: Int? { self == .mas32 ? 32 * 1_073_741_824 : nil }
    var maximo: Int? {
        switch self {
        case .hasta8: return 8 * 1_073_741_824
        case .hasta16: return 16 * 1_073_741_824
        case .hasta32: return 32 * 1_073_741_824
        case .mas32: return nil
        }
    }

    /// En el listado HF `bytes_total` es `null`: el tamaño se traduce a
    /// parámetros (≈2 bytes por parámetro en fp16) y se envía como
    /// `num_parameters` con el formato `min:…,max:…` del contrato.
    public var parametrosHF: String {
        let bytesPorParametro = 2
        let min = (minimo ?? 0) / bytesPorParametro
        let max = maximo.map { $0 / bytesPorParametro }
        return "min:\(min),max:\(max.map(String.init) ?? "")"
    }
}
