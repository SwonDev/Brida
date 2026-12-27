//
//  FiltrosX.swift — por qué se filtra y cómo se ordena lo guardado de X
//

import Foundation
import GestorModelosCore

/// Dentro de cada clase vale cualquiera de lo marcado; entre clases, todo a la vez.
struct FiltrosX: Equatable {
    var categorias: Set<UUID> = []
    var sinCategoria = false
    var autores: Set<String> = []
    var temas: Set<TemaX> = []
    var colecciones: Set<String> = []
    var investigacion: Set<ModeloX.FiltroInvestigacionX> = []
    var contenido: Set<ContenidoX> = []
    var plazo: PlazoX?
    var etiquetas: Set<String> = []
    var soloFavoritas = false
    var soloFueraDeX = false

    var vacio: Bool { self == FiltrosX() }
}

/// Lo que lleva una publicación.
nonisolated enum ContenidoX: String, CaseIterable, Sendable {
    case repositorio, modelo, imagen, video, nota

    var titulo: String { TextosZona02e.t("x.contenido.\(rawValue)") }

    static func de(_ elemento: ElementoX) -> Set<ContenidoX> {
        var suyo = Set<ContenidoX>()
        for recurso in RecursoX.de([elemento]) {
            if recurso.clase == .repositorio { suyo.insert(.repositorio) }
            if recurso.clase == .modelo { suyo.insert(.modelo) }
            if recurso.clase == .video { suyo.insert(.video) }
        }
        for medio in elemento.imagenes { suyo.insert(medio.esVideo ? .video : .imagen) }
        if elemento.marcador?.nota != nil { suyo.insert(.nota) }
        return suyo
    }
}

/// Cuándo se publicó.
nonisolated enum PlazoX: String, CaseIterable, Sendable {
    case semana, mes, ano

    var titulo: String { TextosZona02e.t("x.plazo.\(rawValue)") }

    func desde(_ ahora: Date) -> Date {
        ahora.addingTimeInterval(-86_400 * (self == .semana ? 7 : self == .mes ? 31 : 366))
    }
}

nonisolated enum OrdenX: String, CaseIterable, Sendable {
    /// Lo último que se guardó, que es el orden de los marcadores en X.
    case guardado, guardadoAntiguo, publicado, autor

    var titulo: String { TextosZona02e.t("x.orden.\(rawValue)") }

    func ordenar(_ elementos: [ElementoX]) -> [ElementoX] {
        switch self {
        case .guardado: elementos.sorted { $0.procedencia.capturadaEn > $1.procedencia.capturadaEn }
        case .guardadoAntiguo: elementos.sorted { $0.procedencia.capturadaEn < $1.procedencia.capturadaEn }
        case .publicado:
            elementos.sorted { ($0.raiz.fecha ?? .distantPast, $0.procedencia.capturadaEn) > ($1.raiz.fecha ?? .distantPast, $1.procedencia.capturadaEn) }
        case .autor:
            elementos.sorted { una, otra in
                let orden = una.raiz.usuario.localizedCaseInsensitiveCompare(otra.raiz.usuario)
                return orden == .orderedSame ? una.procedencia.capturadaEn > otra.procedencia.capturadaEn : orden == .orderedAscending
            }
        }
    }
}
