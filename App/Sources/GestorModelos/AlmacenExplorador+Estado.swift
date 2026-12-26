//
//  AlmacenExplorador+Estado.swift — fases y estado de los exploradores
//
//  Parte de los exploradores separada para mantener trozos pequeños.
//  `fase(para:)` convierte los errores tipados del catalogo en estados visibles
//  (401/429).
//

import Foundation
import GestorModelosCore

public enum FaseExplorador: Sendable, Equatable {
    case inicial, cargando, cargandoMas, listo, vacio
    case requiereCuenta(String)
    case limite(reintentarEn: Int?)
    case noDisponible(String)
    case error(String)
}

public struct EstadoListado: Sendable {
    public var fase: FaseExplorador = .inicial
    public var items: [ItemCatalogo] = []
    public var consulta: String = ""
    public var filtros = FiltrosExplorador()
    public var cursor: String?
    public var solicitud: SolicitudExplorar?
    public var capturado: String?
    /// Los filtros de formato/tamaño/licencia se aplican sobre la página leída.
    public var avisoParcial = false
    /// Nota cuando el backend no acepta texto y la consulta se aplica localmente.
    public var notaBusqueda: String?
    /// Consulta aplicada localmente cuando el proveedor no pudo aplicarla
    /// (respaldo de Civitai sin cursor firmado).
    public var filtroLocal: String?
    /// Resultados recibidos del proveedor que no contienen la consulta y no se
    /// muestran; la vista los nombra en lugar de aparentar una coincidencia.
    public var descartados = 0
    /// Modalidades pedidas en la propia consulta de Civitai (vacío = todas).
    /// El backend filtra y el cursor queda firmado con ellas.
    public var modalidades: [String] = []
    /// Páginas seguidas leídas sin modelos visibles por el filtro aplicado.
    public var paginasVacias = 0
    /// Los resultados son los de la portada guardada; la búsqueda de ahora está en marcha.
    var desdePortada = false

    public init() {}
}

extension AlmacenExplorador {
    static func fase(para error: Error) -> FaseExplorador {
        guard let catalogo = error as? ErrorCatalogo else {
            return .error(TextosZona02a.t("zona02a.almacenexploradorestadoswift.001"))
        }
        switch catalogo {
        case let .cuenta(mensaje): return .requiereCuenta(mensaje)
        case let .limite(reintentarEn, _): return .limite(reintentarEn: reintentarEn)
        case let .noDisponible(mensaje): return .noDisponible(mensaje)
        case let .fallo(_, mensaje), let .datosInvalidos(mensaje): return .error(mensaje)
        }
    }
}
