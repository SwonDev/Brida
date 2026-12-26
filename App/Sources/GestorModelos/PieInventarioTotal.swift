//
//  PieInventarioTotal.swift — decisión 5: el pie del Inventario
//
//  El pie no puede decir «INVENTARIO 0 B» mientras lista modelos: su total sale
//  de la misma fuente que las filas visibles, la suma de los tamaños de los
//  modelos listados. Los de tamaño desconocido no suman y el pie lo indica con
//  una cota («≥ 23,4 GiB») y un aviso de cuántos faltan por medir.
import Foundation
import GestorModelosCore

/// Una fila listada y su tamaño en disco; `nil` = el backend no lo midió.
struct FilaTamanoInventario: Equatable, Identifiable {
    let id: String
    let bytes: Int64?
}

/// Total del pie a partir de las filas listadas.
enum PieInventarioTotal {
    struct Resultado: Equatable {
        /// Suma de los tamaños conocidos de las filas listadas.
        let bytes: Int64
        /// Filas listadas sin tamaño medido (no suman).
        let sinMedir: Int

        /// Hay filas sin medir: el total es una cota inferior, no el total exacto.
        var esCota: Bool { sinMedir > 0 }
    }

    /// Con la lista completa manda el total del servicio, que cuenta una sola vez los archivos que comparten
    /// varios modelos; una lista filtrada solo puede sumar lo que enseña.
    static func calcular(_ filas: [FilaTamanoInventario], inventario: InventarioGestion? = nil) -> Resultado {
        var bytes: Int64 = 0
        var sinMedir = 0
        for fila in filas {
            if let bytesFila = fila.bytes {
                bytes += bytesFila
            } else {
                sinMedir += 1
            }
        }
        if let inventario, bytes > 0,
           Set(inventario.modelos.filter { $0.bytesTotal != nil }.map(\.id)).isSubset(of: filas.map(\.id)) {
            bytes = inventario.bytesTotal
        }
        return Resultado(bytes: bytes, sinMedir: sinMedir)
    }

    /// «23,4 GiB» exacto, «≥ 23,4 GiB» cuando hay filas sin medir o «Sin dato» si no se midió ninguna.
    static func texto(_ resultado: Resultado) -> String {
        if resultado.esCota, resultado.bytes == 0 { return FormatoNumeros.textoCatalogo("formato.sinDato") }
        let valor = FormatoNumeros.bytes(resultado.bytes)
        return resultado.esCota ? "≥ \(valor)" : valor
    }

    /// Aviso del pie cuando el total es cota: cuántas filas faltan por medir.
    static func nota(_ resultado: Resultado) -> String? {
        guard resultado.esCota else { return nil }
        let cuenta = TextosZona02b.cantidad(resultado.sinMedir, uno: "zona02b.pieinventariototalswift.002",
                                             varios: "zona02b.pieinventariototalswift.003")
        return TextosZona02b.texto("zona02b.pieinventariototalswift.001", [cuenta])
    }
}