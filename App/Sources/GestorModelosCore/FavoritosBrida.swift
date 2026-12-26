//
//  FavoritosBrida.swift — favoritos y colecciones
//
//  Estado puro y Codable: sin UserDefaults ni SwiftUI. Toda lectura externa
//  pasa por `decodificar`, que valida versión, recorta texto y descarta ids
//  imposibles antes de que lleguen a la interfaz. Nada de contenido del prompt.
//

import Foundation

public enum ProveedorFavorito: String, Codable, Sendable, CaseIterable {
    case hf, civitai

    public var titulo: String {
        switch self {
        case .hf: return "Hugging Face"
        case .civitai: return "Civitai"
        }
    }
}

public struct FavoritoBrida: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public var proveedor: ProveedorFavorito
    public var modeloId: String
    public var titulo: String
    public var modalidad: String?
    public var coleccionId: String?
    public var anadido: String

    public init(
        id: String? = nil, proveedor: ProveedorFavorito, modeloId: String,
        titulo: String, modalidad: String? = nil, coleccionId: String? = nil,
        anadido: String? = nil
    ) {
        self.id = id ?? "\(proveedor.rawValue):\(modeloId)"
        self.proveedor = proveedor
        self.modeloId = modeloId
        self.titulo = titulo
        self.modalidad = modalidad
        self.coleccionId = coleccionId
        self.anadido = anadido ?? Self.fechaAhora()
    }

    /// Fecha de alta en ISO 8601 UTC, la que se guarda en `favoritos.json`.
    /// Antes todos los favoritos nacían con el 1 de enero de 2026 fijo.
    public static func fechaAhora(_ fecha: Date = Date()) -> String {
        formateadorISO.string(from: fecha)
    }

    /// Una fecha guardada solo se conserva si es ISO 8601 de verdad; una vacía
    /// o corrupta se sustituye por la de ahora en vez de quedar así para siempre.
    public static func fechaValida(_ texto: String?) -> Bool {
        guard let texto, !texto.isEmpty else { return false }
        return formateadorISO.date(from: texto) != nil
    }

    private static var formateadorISO: ISO8601DateFormatter {
        let formateador = ISO8601DateFormatter()
        formateador.formatOptions = [.withInternetDateTime]
        formateador.timeZone = TimeZone(secondsFromGMT: 0)
        return formateador
    }
}

public struct ColeccionBrida: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public var nombre: String

    public init(id: String, nombre: String) {
        self.id = id
        self.nombre = nombre
    }
}

/// Filtros de la vista de favoritos: `nil` significa «todos».
public struct FiltrosFavoritos: Sendable, Equatable {
    public var fuente: ProveedorFavorito?
    public var modalidad: String?
    public var coleccionId: String?
    public var texto: String

    public init(fuente: ProveedorFavorito? = nil, modalidad: String? = nil,
                coleccionId: String? = nil, texto: String = "") {
        self.fuente = fuente
        self.modalidad = modalidad
        self.coleccionId = coleccionId
        self.texto = texto
    }
}

public struct EstadoFavoritos: Codable, Sendable, Equatable {
    public static let version = 1
    public static let maximoElementos = 2000

    public var version: Int
    public var favoritos: [FavoritoBrida]
    public var colecciones: [ColeccionBrida]

    public init(version: Int = Self.version,
                favoritos: [FavoritoBrida] = [],
                colecciones: [ColeccionBrida] = []) {
        self.version = version
        self.favoritos = favoritos
        self.colecciones = colecciones
    }

    public static let vacio = EstadoFavoritos()

    public func codificada() -> Data? {
        try? JSONEncoder().encode(self)
    }

    /// Distingue «no hay favoritos» de «hay un archivo que esta Brida no sabe leer».
    public static func seEntiende(_ datos: Data?) -> Bool {
        guard let datos else { return false }
        do { return try JSONDecoder().decode(EstadoFavoritos.self, from: datos).version == version } catch { return false }
    }

    /// Una lectura corrupta, de otra versión o con datos imposibles no produce
    /// efectos: se queda vacía. El llamador conserva su estado anterior.
    public static func decodificar(_ datos: Data?) -> EstadoFavoritos {
        guard let datos,
              let crudo = try? JSONDecoder().decode(EstadoFavoritos.self, from: datos),
              crudo.version == version else { return vacio }
        var resultado = vacio
        var vistos: Set<String> = []
        for favorito in crudo.favoritos.prefix(maximoElementos) {
            guard let limpio = normalizar(favorito), !vistos.contains(limpio.id) else { continue }
            vistos.insert(limpio.id)
            resultado.favoritos.append(limpio)
        }
        var idsColecciones: Set<String> = []
        for coleccion in crudo.colecciones.prefix(200) {
            guard let id = texto(coleccion.id, maximo: 80), let nombre = texto(coleccion.nombre, maximo: 80),
                  !id.isEmpty, !nombre.isEmpty, !idsColecciones.contains(id) else { continue }
            idsColecciones.insert(id)
            resultado.colecciones.append(ColeccionBrida(id: id, nombre: nombre))
        }
        let validas = idsColecciones
        resultado.favoritos = resultado.favoritos.map { favorito in
            var copia = favorito
            if let id = copia.coleccionId, !validas.contains(id) { copia.coleccionId = nil }
            return copia
        }
        return resultado
    }

    public func filtrados(_ filtros: FiltrosFavoritos = FiltrosFavoritos()) -> [FavoritoBrida] {
        let aguja = filtros.texto.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return favoritos.filter { favorito in
            if let fuente = filtros.fuente, favorito.proveedor != fuente { return false }
            if let modalidad = filtros.modalidad, favorito.modalidad != modalidad { return false }
            if let coleccion = filtros.coleccionId, favorito.coleccionId != coleccion { return false }
            if aguja.isEmpty { return true }
            return favorito.titulo.lowercased().contains(aguja)
                || favorito.modeloId.lowercased().contains(aguja)
        }
    }

    public func contiene(proveedor: ProveedorFavorito, modeloId: String) -> Bool {
        favoritos.contains { $0.proveedor == proveedor && $0.modeloId == modeloId }
    }

    public func alternar(_ favorito: FavoritoBrida) -> EstadoFavoritos {
        contiene(proveedor: favorito.proveedor, modeloId: favorito.modeloId)
            ? quitar(proveedor: favorito.proveedor, modeloId: favorito.modeloId)
            : agregar(favorito)
    }

    public func agregar(_ favorito: FavoritoBrida) -> EstadoFavoritos {
        guard let limpio = Self.normalizar(favorito), !contiene(proveedor: limpio.proveedor, modeloId: limpio.modeloId),
              favoritos.count < Self.maximoElementos else { return self }
        var copia = self
        copia.favoritos.insert(limpio, at: 0)
        return copia
    }

    public func quitar(proveedor: ProveedorFavorito, modeloId: String) -> EstadoFavoritos {
        var copia = self
        copia.favoritos.removeAll { $0.proveedor == proveedor && $0.modeloId == modeloId }
        return copia
    }

    public func actualizar(
        proveedor: ProveedorFavorito,
        modeloId: String,
        titulo: String,
        modalidad: String?,
        coleccionId: String?
    ) -> EstadoFavoritos {
        guard let indice = favoritos.firstIndex(where: { $0.proveedor == proveedor && $0.modeloId == modeloId }),
              let tituloLimpio = Self.texto(titulo, maximo: 200), !tituloLimpio.isEmpty,
              coleccionId == nil || colecciones.contains(where: { $0.id == coleccionId }) else { return self }
        var copia = self
        copia.favoritos[indice].titulo = tituloLimpio
        copia.favoritos[indice].modalidad = Self.texto(modalidad, maximo: 80)
        copia.favoritos[indice].coleccionId = coleccionId
        return copia
    }

    public func crearColeccion(nombre: String) -> EstadoFavoritos {
        guard let limpio = Self.texto(nombre, maximo: 80), !limpio.isEmpty,
              !colecciones.contains(where: { $0.nombre.caseInsensitiveCompare(limpio) == .orderedSame }),
              colecciones.count < 200 else { return self }
        var copia = self
        let id = "col-\(UUID().uuidString.prefix(8))"
        copia.colecciones.append(ColeccionBrida(id: id, nombre: limpio))
        return copia
    }

    public func renombrarColeccion(_ id: String, nombre: String) -> EstadoFavoritos {
        guard let limpio = Self.texto(nombre, maximo: 80), !limpio.isEmpty,
              let indice = colecciones.firstIndex(where: { $0.id == id }),
              !colecciones.contains(where: { $0.id != id && $0.nombre.caseInsensitiveCompare(limpio) == .orderedSame })
        else { return self }
        var copia = self
        copia.colecciones[indice].nombre = limpio
        return copia
    }

    public func eliminarColeccion(_ id: String) -> EstadoFavoritos {
        var copia = self
        copia.colecciones.removeAll { $0.id == id }
        copia.favoritos = copia.favoritos.map { favorito in
            var item = favorito
            if item.coleccionId == id { item.coleccionId = nil }
            return item
        }
        return copia
    }

    public func asignar(coleccionId: String?, proveedor: ProveedorFavorito, modeloId: String) -> EstadoFavoritos {
        guard coleccionId == nil || colecciones.contains(where: { $0.id == coleccionId }) else { return self }
        var copia = self
        if let i = copia.favoritos.firstIndex(where: { $0.proveedor == proveedor && $0.modeloId == modeloId }) {
            copia.favoritos[i].coleccionId = coleccionId
        }
        return copia
    }

    public func nombreColeccion(_ id: String?) -> String? {
        guard let id else { return nil }
        return colecciones.first { $0.id == id }?.nombre
    }

    /// Conserva los datos locales y agrega favoritos importados sin duplicar
    /// modelos ni sobrescribir colecciones con el mismo identificador.
    public func fusionando(_ entrante: EstadoFavoritos) -> EstadoFavoritos {
        let local = Self.decodificar(codificada())
        let importado = Self.decodificar(entrante.codificada())
        var colecciones = local.colecciones
        var destinosColeccion: [String: String] = [:]

        for coleccion in importado.colecciones {
            if let mismaId = colecciones.first(where: { $0.id == coleccion.id }) {
                if mismaId.nombre.localizedCaseInsensitiveCompare(coleccion.nombre) == .orderedSame {
                    destinosColeccion[coleccion.id] = mismaId.id
                    continue
                }
            }
            if let mismoNombre = colecciones.first(where: {
                $0.nombre.localizedCaseInsensitiveCompare(coleccion.nombre) == .orderedSame
            }) {
                destinosColeccion[coleccion.id] = mismoNombre.id
                continue
            }
            guard colecciones.count < 200 else { continue }
            let id = colecciones.contains(where: { $0.id == coleccion.id })
                ? Self.idImportadoUnico() : coleccion.id
            colecciones.append(ColeccionBrida(id: id, nombre: coleccion.nombre))
            destinosColeccion[coleccion.id] = id
        }

        var favoritos = local.favoritos
        var identidades = Set(favoritos.map(Self.identidad))
        var ids = Set(favoritos.map(\.id))
        for favorito in importado.favoritos where favoritos.count < Self.maximoElementos {
            guard identidades.insert(Self.identidad(favorito)).inserted else { continue }
            let coleccionId = favorito.coleccionId.flatMap { destinosColeccion[$0] }
            var id = favorito.id
            if ids.contains(id) { id = Self.idImportadoUnico() }
            ids.insert(id)
            favoritos.append(FavoritoBrida(
                id: id, proveedor: favorito.proveedor, modeloId: favorito.modeloId,
                titulo: favorito.titulo, modalidad: favorito.modalidad,
                coleccionId: coleccionId, anadido: favorito.anadido
            ))
        }
        return EstadoFavoritos(favoritos: favoritos, colecciones: colecciones)
    }

    public var modalidades: [String] {
        Array(Set(favoritos.compactMap { $0.modalidad })).sorted()
    }

    private static func normalizar(_ favorito: FavoritoBrida) -> FavoritoBrida? {
        guard let modeloId = texto(favorito.modeloId, maximo: 160), !modeloId.isEmpty,
              modeloId.unicodeScalars.allSatisfy({ $0.value > 0x20 }),
              let titulo = texto(favorito.titulo, maximo: 200), !titulo.isEmpty else { return nil }
        var copia = favorito
        copia.modeloId = modeloId
        copia.titulo = titulo
        copia.modalidad = texto(favorito.modalidad, maximo: 80)
        copia.coleccionId = texto(favorito.coleccionId, maximo: 80)
        copia.anadido = FavoritoBrida.fechaValida(copia.anadido) ? copia.anadido : FavoritoBrida.fechaAhora()
        return copia
    }

    private static func identidad(_ favorito: FavoritoBrida) -> String {
        "\(favorito.proveedor.rawValue)\u{0}\(favorito.modeloId)"
    }

    private static func idImportadoUnico() -> String {
        "importado-\(UUID().uuidString.lowercased())"
    }

    private static func texto(_ valor: String?, maximo: Int) -> String? {
        guard let valor else { return nil }
        let limpio = valor.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.unicodeScalars.contains(where: { $0.value < 0x20 }) else { return nil }
        return String(limpio.prefix(maximo))
    }
}
