//
//  ColectorSalida.swift — presupuesto agregado de stdout+stderr en memoria
//
//  Los flujos del hijo se leen por Pipe y se acumulan aquí: NUNCA tocan disco.
//  El presupuesto es agregado (un contador para ambos flujos) y se recorta el
//  exceso para no crecer sin cota. Sincronizado para los handlers de lectura.
//

import Foundation

public final class ColectorSalida: @unchecked Sendable {
    private let candado = NSLock()
    private var salida = Data()
    private var errores = Data()
    private var total = 0
    private let limite: Int
    private var excedido = false

    public init(limite: Int) { self.limite = limite }

    /// Devuelve `true` en el fragmento que cruza el presupuesto agregado.
    public func agregar(_ datos: Data, esError: Bool) -> Bool {
        candado.lock()
        defer { candado.unlock() }
        total += datos.count
        let cabida = max(0, limite - (total - datos.count))
        let aceptados = datos.prefix(cabida)
        if esError { errores.append(contentsOf: aceptados) }
        else { salida.append(contentsOf: aceptados) }
        if total > limite && !excedido {
            excedido = true
            return true
        }
        return false
    }

    public var resultado: (datos: Data, errores: Data, excedido: Bool) {
        candado.lock()
        defer { candado.unlock() }
        return (salida, errores, excedido)
    }
}
