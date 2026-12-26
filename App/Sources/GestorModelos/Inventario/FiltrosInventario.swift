//
//  FiltrosInventario.swift — facetas combinables y selección del Inventario
//
//  Lógica pura, sin SwiftUI ni backend. Dentro de una faceta los valores elegidos
//  se combinan con «o»; entre facetas, con «y». Una faceta sin valores no filtra.
//  Modalidad, motor, estado, tamaño y origen salen de datos reales: la modalidad
//  la declara el backend, el tamaño lo mide la gestión de disco y el origen lo
//  declara la actualización del modelo. Lo que falta cae en «Sin dato».
//

import Foundation
import GestorModelosCore

/// Estado de carga del modelo, con las mismas palabras que la insignia de su fila.
enum EstadoFacetaInventario: String, CaseIterable, Codable, Sendable, Identifiable {
    case activo, servicio, ocioso

    init(_ fila: FilaModelo) {
        self = fila.esServicioEnMarcha ? .servicio : fila.modelo.activo ? .activo : .ocioso
    }

    var id: String { rawValue }

    /// Lo cargado, lo que está en marcha y lo parado, en ese orden.
    var orden: Int { Self.allCases.firstIndex(of: self) ?? 0 }

    var titulo: String {
        switch self {
        case .activo: TextosZona02c.etiquetaCarga(.cargado)
        case .servicio: TextosZona02c.etiquetaCarga(.cargado, servicio: true)
        case .ocioso: TextosZona02c.etiquetaCarga(.parado)
        }
    }
}

/// Tamaño en disco medido por la gestión. Sin medida, la fila queda en «Sin dato».
enum TamanoFacetaInventario: String, CaseIterable, Codable, Sendable, Identifiable {
    case hastaUnGib, unoACincoGib, cincoAVeinteGib, masDeVeinteGib, sinDato

    var id: String { rawValue }

    var titulo: String {
        switch self {
        case .hastaUnGib: TextosZona02b.texto("zona02b.inventariofiltrosinventarioswift.003", [FormatoNumeros.bytes(gib: 1)])
        case .unoACincoGib: TextosZona02b.texto("zona02b.inventariofiltrosinventarioswift.004", [FormatoNumeros.bytes(gib: 1), FormatoNumeros.bytes(gib: 5)])
        case .cincoAVeinteGib: TextosZona02b.texto("zona02b.inventariofiltrosinventarioswift.005", [FormatoNumeros.bytes(gib: 5), FormatoNumeros.bytes(gib: 20)])
        case .masDeVeinteGib: TextosZona02b.texto("zona02b.inventariofiltrosinventarioswift.006", [FormatoNumeros.bytes(gib: 20)])
        case .sinDato: TextosZona02b.texto("zona02b.inventariofiltrosinventarioswift.007")
        }
    }

    static func de(bytes: Int64?) -> TamanoFacetaInventario {
        guard let bytes, bytes > 0 else { return .sinDato }
        let gib = Double(bytes) / 1_073_741_824
        switch gib {
        case ..<1: return .hastaUnGib
        case ..<5: return .unoACincoGib
        case ..<20: return .cincoAVeinteGib
        default: return .masDeVeinteGib
        }
    }
}

/// Procedencia del modelo, leída de la actualización que declara el backend.
enum OrigenFacetaInventario: String, CaseIterable, Codable, Sendable, Identifiable {
    case huggingFace, civitai, sinDato

    var id: String { rawValue }

    var titulo: String {
        switch self {
        case .huggingFace: "Hugging Face"
        case .civitai: "Civitai"
        case .sinDato: TextosZona02b.texto("zona02b.inventariofiltrosinventarioswift.007")
        }
    }

    /// `actualizaciones` publica `huggingface`; `hf` sigue aceptándose por
    /// compatibilidad con cachés anteriores. Ningún otro valor se infiere: sin
    /// procedencia, «Sin dato».
    static func de(origen: String?) -> OrigenFacetaInventario {
        switch origen {
        case "huggingface", "hf": .huggingFace
        case "civitai": .civitai
        default: .sinDato
        }
    }
}

/// Un valor elegido en una faceta. Los motores y modalidades guardan su clave cruda.
enum ValorFaceta: Hashable, Codable, Sendable {
    case modalidad(String)
    case motor(String)
    case estado(EstadoFacetaInventario)
    case tamano(TamanoFacetaInventario)
    case origen(OrigenFacetaInventario)
}

/// Datos de una fila que los filtros necesitan, sin tipos de interfaz.
///
/// El texto de búsqueda se calcula UNA vez, al construir el dato: un pase del
/// filtro con 10.000 filas no vuelve a componer nombres ni a pasar a minúsculas.
struct DatosFiltroFila: Equatable, Sendable {
    let id: String
    let nombre: String
    /// Claves de modalidad que declara el backend para la fila (vacío = sin clasificar).
    let claves: [String?]
    /// Motor actual de la fila; nil si no tiene motor asignado.
    let motor: String?
    let estado: EstadoFacetaInventario
    let bytesEnDisco: Int64?
    let origen: String?
    /// Nombre, id y motor en minúsculas: la aguja de la búsqueda de texto.
    let busqueda: String

    init(id: String, nombre: String = "", claves: [String?], motor: String?,
         estado: EstadoFacetaInventario, bytesEnDisco: Int64?, origen: String?) {
        self.id = id
        self.nombre = nombre
        self.claves = claves
        self.motor = motor
        self.estado = estado
        self.bytesEnDisco = bytesEnDisco
        self.origen = origen
        busqueda = [nombre, id, motor ?? ""].joined(separator: " ").lowercased()
    }
}

extension DatosFiltroFila {
    /// Todos los valores de faceta que esta fila cumple. Sirve para contar cuántas
    /// filas tiene cada opción de los filtros en una sola pasada.
    var valoresFaceta: [ValorFaceta] {
        var valores = claves.compactMap { clave in
            ModalidadBrida.desdeClave(clave).map { ValorFaceta.modalidad($0.rawValue) }
        }
        valores.append(.motor(motor ?? ""))
        valores.append(.estado(estado))
        valores.append(.tamano(TamanoFacetaInventario.de(bytes: bytesEnDisco)))
        valores.append(.origen(OrigenFacetaInventario.de(origen: origen)))
        return Array(Set(valores))
    }
}

/// Filtros del Inventario. Se guardan como un único conjunto de valores para que
/// persistan al cambiar de vista y entre sesiones.
struct FacetasInventario: Codable, Equatable, Sendable {
    private(set) var valores: Set<ValorFaceta> = []

    var activos: Int { valores.count }
    var estaVacio: Bool { valores.isEmpty }

    func elegido(_ valor: ValorFaceta) -> Bool { valores.contains(valor) }

    /// Añade el valor si falta y lo quita si ya estaba.
    mutating func alternar(_ valor: ValorFaceta) {
        if !valores.insert(valor).inserted { valores.remove(valor) }
    }

    mutating func quitar(_ valor: ValorFaceta) { valores.remove(valor) }

    mutating func limpiar() { valores.removeAll() }

    /// Valores elegidos agrupados por faceta. Un pase del filtro los resuelve
    /// UNA vez y compara con conjuntos; no recompone arrays por fila.
    struct Resueltas: Sendable {
        var modalidades: Set<String> = []
        var motores: Set<String> = []
        var estados: Set<EstadoFacetaInventario> = []
        var tamanos: Set<TamanoFacetaInventario> = []
        var origenes: Set<OrigenFacetaInventario> = []

        var vacio: Bool {
            modalidades.isEmpty && motores.isEmpty && estados.isEmpty && tamanos.isEmpty && origenes.isEmpty
        }
    }

    /// Agrupa los valores elegidos por faceta. Se llama una vez por pase.
    var resueltas: Resueltas {
        var agrupadas = Resueltas()
        for valor in valores {
            switch valor {
            case let .modalidad(clave): agrupadas.modalidades.insert(clave)
            case let .motor(clave): agrupadas.motores.insert(clave)
            case let .estado(estado): agrupadas.estados.insert(estado)
            case let .tamano(tamano): agrupadas.tamanos.insert(tamano)
            case let .origen(origen): agrupadas.origenes.insert(origen)
            }
        }
        return agrupadas
    }

    /// Una fila pasa si cumple cada faceta que tenga valores elegidos.
    func coincide(_ fila: DatosFiltroFila) -> Bool {
        Self.pasa(fila, resueltas: resueltas)
    }

    /// Igual que `coincide(_:)`, con los valores ya agrupados para el pase.
    static func pasa(_ fila: DatosFiltroFila, resueltas: Resueltas) -> Bool {
        if resueltas.vacio { return true }
        if !resueltas.modalidades.isEmpty {
            let declaradas = fila.claves.compactMap { ModalidadBrida.desdeClave($0)?.rawValue }
            guard declaradas.contains(where: { resueltas.modalidades.contains($0) }) else { return false }
        }
        if !resueltas.motores.isEmpty, !resueltas.motores.contains(fila.motor ?? "") { return false }
        if !resueltas.estados.isEmpty,
           !resueltas.estados.contains(fila.estado) { return false }
        if !resueltas.tamanos.isEmpty,
           !resueltas.tamanos.contains(TamanoFacetaInventario.de(bytes: fila.bytesEnDisco)) {
            return false
        }
        if !resueltas.origenes.isEmpty,
           !resueltas.origenes.contains(OrigenFacetaInventario.de(origen: fila.origen)) {
            return false
        }
        return true
    }
}

/// Pase del filtro del Inventario. Recorre la lista una sola vez y consulta los
/// datos por id en un diccionario: ni decodifica facetas ni busca en arrays por
/// fila. Con la lista ya ordenada, filtrar no reordena.
enum FiltroInventario {
    /// ¿La fila pasa la búsqueda y las facetas? `consulta` llega en minúsculas.
    static func incluida(_ fila: DatosFiltroFila, consulta: String,
                         resueltas: FacetasInventario.Resueltas) -> Bool {
        if !consulta.isEmpty, !fila.busqueda.contains(consulta) { return false }
        return FacetasInventario.pasa(fila, resueltas: resueltas)
    }

    /// Cuántos modelos de la lista tiene cada valor: los mismos que quedan al elegirlo. `ids` son los de la lista, sin las piezas,
    /// que van aparte. Usa el índice ya construido: no decodifica ni busca nada por fila.
    static func recuentos(ids: [String], datos: [String: DatosFiltroFila]) -> [ValorFaceta: Int] {
        var conteo: [ValorFaceta: Int] = [:]
        for id in ids {
            for valor in datos[id]?.valoresFaceta ?? [] { conteo[valor, default: 0] += 1 }
        }
        return conteo
    }

    /// Ids que pasan, en el mismo orden en que llegan.
    static func filtrar(ids: [String], datos: [String: DatosFiltroFila], consulta: String,
                        facetas: FacetasInventario) -> [String] {
        let resueltas = facetas.resueltas
        var salida: [String] = []
        salida.reserveCapacity(ids.count)
        for id in ids {
            guard let fila = datos[id], incluida(fila, consulta: consulta, resueltas: resueltas) else {
                continue
            }
            salida.append(id)
        }
        return salida
    }
}

/// Selección múltiple del Inventario. Se mantiene aunque el filtro oculte filas:
/// el lote actúa sobre la selección completa y la barra cuenta las ocultas.
enum SeleccionInventario {
    /// Quita de la selección los modelos que ya no existen en el inventario.
    static func conciliar(_ seleccion: Set<String>, existentes: Set<String>) -> Set<String> {
        seleccion.intersection(existentes)
    }

    /// Cuántos elementos seleccionados no se ven con el filtro actual.
    static func ocultosPorFiltro(_ seleccion: Set<String>, visibles: Set<String>) -> Int {
        seleccion.subtracting(visibles).count
    }
}
