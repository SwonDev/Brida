//
//  Bandera.swift — indicador atómico para la carrera con el cronómetro
//

import Foundation

public final class Bandera: @unchecked Sendable {
    private let candado = NSLock()
    private var puesta = false

    public init() {}

    public func marcar() {
        candado.lock()
        puesta = true
        candado.unlock()
    }

    public var valor: Bool {
        candado.lock()
        defer { candado.unlock() }
        return puesta
    }
}
