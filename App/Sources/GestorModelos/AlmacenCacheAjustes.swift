//
//  AlmacenCacheAjustes.swift — tamaños, tope y purga LRU de la caché de Brida
//
//  Mide y purga solo las dos cachés de Brida: la instantánea de último estado (de
//  tamaño fijo, 6 MB) y la carpeta de miniaturas. La purga actúa únicamente sobre
//  los ficheros que el índice de esa carpeta reconoce; nunca sale de ella.
//

import Foundation
import GestorModelosCore
import Observation

@Observable
@MainActor
final class AlmacenCacheAjustes {
    struct Informe: Equatable {
        /// `nil` mientras no existe la instantánea (primer arranque o sin la biblioteca).
        var instantaneaBytes: Int64?
        /// `nil` si la biblioteca no está montada: no hay caché de miniaturas que medir.
        var miniaturasBytes: Int?
        var tope: Int
    }

    private(set) var informe: Informe?
    private(set) var ocupado = false
    private(set) var mensaje: String?

    private let disco: CacheDiscoImagenes?
    private let instantanea: RutaDeBrida?
    private var directorioInstantanea: URL? { instantanea?.wrappedValue }

    init(
        disco: CacheDiscoImagenes? = CargadorImagenes.compartido.discoMiniaturas,
        directorioInstantanea: URL? = InstantaneaLayoutAlmacen.porOmision().url.deletingLastPathComponent()
    ) {
        self.disco = disco
        instantanea = directorioInstantanea.map(RutaDeBrida.init)
    }

    var hayDisco: Bool { disco != nil }

    /// Bajar el tope por debajo de lo ocupado borra miniaturas: la vista lo confirma antes.
    func bajaRequiereConfirmacion(tope nuevo: Int) -> Bool {
        (informe?.miniaturasBytes ?? 0) > nuevo
    }

    func cargar() async {
        informe = await medir()
    }

    /// Guarda el tope y recorta por LRU lo que lo supere. Nada cambia si el archivo no se puede escribir.
    func fijarTope(_ nuevo: Int) async {
        guard let disco else {
            mensaje = Self.sinDisco
            return
        }
        guard !ocupado else { return }
        ocupado = true
        defer { ocupado = false }
        do {
            try PresupuestoCacheMiniaturas.guardar(nuevo, paraMiniaturas: disco.directorio)
        } catch {
            mensaje = TextosZona02a.t("zona02a.almacencacheajustesswift.001")
            return
        }
        let liberados = await disco.fijarLimite(nuevo)
        mensaje = liberados > 0
            ? TextosZona02a.t("zona02a.almacencacheajustesswift.002", String(describing: (Self.texto(nuevo))), String(describing: (Self.texto(liberados))))
            : TextosZona02a.t("zona02a.almacencacheajustesswift.003", String(describing: (Self.texto(nuevo))))
        informe = await medir()
    }

    /// Purga LRU con confirmación previa de la vista: deja las miniaturas en la mitad del tope.
    func purgarMenosUsadas() async {
        guard let disco else {
            mensaje = Self.sinDisco
            return
        }
        guard !ocupado, let tope = informe?.tope else { return }
        ocupado = true
        defer { ocupado = false }
        let liberados = await disco.purgar(hasta: tope / 2)
        mensaje = liberados > 0
            ? TextosZona02a.t("zona02a.almacencacheajustesswift.004", String(describing: (Self.texto(liberados))))
            : TextosZona02a.t("zona02a.almacencacheajustesswift.005")
        informe = await medir()
    }

    /// Vacía todas las miniaturas con la misma purga del panel. Devuelve los bytes liberados (0 sin la biblioteca).
    func vaciarMiniaturas() async -> Int {
        guard let disco else { return 0 }
        let liberados = await disco.purgar(hasta: 0)
        informe = await medir()
        return liberados
    }

    private func medir() async -> Informe {
        guard let disco else {
            return Informe(instantaneaBytes: tamanoInstantanea(),
                           miniaturasBytes: nil,
                           tope: PresupuestoCacheMiniaturas.porOmision)
        }
        return Informe(instantaneaBytes: tamanoInstantanea(),
                       miniaturasBytes: await disco.bytesTotales,
                       tope: PresupuestoCacheMiniaturas.leer(paraMiniaturas: disco.directorio))
    }

    private func tamanoInstantanea() -> Int64? {
        guard let directorioInstantanea else { return nil }
        let ruta = AlmacenInstantaneasSQLite.url(en: directorioInstantanea).path
        guard let tamano = try? FileManager.default.attributesOfItem(atPath: ruta)[.size] as? NSNumber else {
            return nil
        }
        return tamano.int64Value
    }

    private static var sinDisco: String {
        TextosZona02a.t("zona02a.almacencacheajustesswift.006", String(describing: (NombreAlmacenamiento.actual.alInicio)))
    }

    static func texto(_ bytes: Int) -> String { texto(Int64(bytes)) }

    static func texto(_ bytes: Int64) -> String { FormatoNumeros.bytes(bytes) }
}
