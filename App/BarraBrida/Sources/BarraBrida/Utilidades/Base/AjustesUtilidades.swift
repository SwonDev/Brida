//
//  AjustesUtilidades.swift — qué está encendido, en qué orden y con qué atajo
//
//  Un archivo propio, aparte del plegado de las secciones: aquel solo guarda sí o no. Una utilidad que esta versión no
//  conoce se conserva al guardar, para que volver a una versión anterior de Brida no la apague.
//

import Foundation

public struct AjustesUtilidades: Codable, Equatable, Sendable {
    /// Las encendidas, en el orden del panel. Son textos para no perder las de una versión posterior.
    private(set) var orden: [String] = []
    private(set) var ocultas: Set<String> = []
    private(set) var atajos: [String: AtajoGlobal] = [:]
    /// Si lo último que se miró fue la pestaña de utilidades.
    public var enUtilidades = false

    public init() {}

    public init(from decoder: any Decoder) throws {
        let caja = try decoder.container(keyedBy: CodingKeys.self)
        orden = try caja.decodeIfPresent([String].self, forKey: .orden) ?? []
        ocultas = try caja.decodeIfPresent(Set<String>.self, forKey: .ocultas) ?? []
        atajos = try caja.decodeIfPresent([String: AtajoGlobal].self, forKey: .atajos) ?? [:]
        enUtilidades = try caja.decodeIfPresent(Bool.self, forKey: .enUtilidades) ?? false
    }

    var encendidas: [IdUtilidadBarra] { orden.compactMap(IdUtilidadBarra.init(rawValue:)) }

    func encendida(_ id: IdUtilidadBarra) -> Bool { orden.contains(id.rawValue) }
    func oculta(_ id: IdUtilidadBarra) -> Bool { ocultas.contains(id.rawValue) }
    func atajo(_ clave: ClaveAtajo) -> AtajoGlobal? { atajos[clave.texto] }
    func atajo(_ id: IdUtilidadBarra) -> AtajoGlobal? { atajo(ClaveAtajo(id)) }

    mutating func encender(_ id: IdUtilidadBarra) {
        if !encendida(id) { orden.append(id.rawValue) }
    }

    mutating func apagar(_ id: IdUtilidadBarra) {
        orden.removeAll { $0 == id.rawValue }
        ocultas.remove(id.rawValue)
        atajos = atajos.filter { $0.key != id.rawValue && !$0.key.hasPrefix(id.rawValue + "/") }
    }

    mutating func ocultar(_ id: IdUtilidadBarra, _ si: Bool) {
        if si { ocultas.insert(id.rawValue) } else { ocultas.remove(id.rawValue) }
    }

    mutating func ponerAtajo(_ atajo: AtajoGlobal?, a clave: ClaveAtajo) { atajos[clave.texto] = atajo }

    /// Una posición arriba o abajo entre las que esta versión conoce. `false` si ya estaba en el borde.
    @discardableResult
    mutating func mover(_ id: IdUtilidadBarra, haciaArriba: Bool, entre visibles: [IdUtilidadBarra]) -> Bool {
        guard let lugar = visibles.firstIndex(of: id) else { return false }
        let destino = lugar + (haciaArriba ? -1 : 1)
        guard visibles.indices.contains(destino),
              let una = orden.firstIndex(of: id.rawValue), let otra = orden.firstIndex(of: visibles[destino].rawValue)
        else { return false }
        orden.swapAt(una, otra)
        return true
    }
}

@MainActor
public protocol AlmacenAjustesUtilidades {
    /// `nil` si no hay o no se entienden.
    func leer() -> AjustesUtilidades?
    func guardar(_ ajustes: AjustesUtilidades) throws
}

public struct AjustesUtilidadesArchivo: AlmacenAjustesUtilidades {
    let url: URL

    public init(url: URL) { self.url = url }

    public func leer() -> AjustesUtilidades? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(AjustesUtilidades.self, from: $0) }
    }

    public func guardar(_ ajustes: AjustesUtilidades) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.prettyPrinted, .sortedKeys]
        try codificador.encode(ajustes).write(to: url, options: .atomic)
    }
}
