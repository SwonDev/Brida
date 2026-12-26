//
//  TrabajoPropioBrida.swift — cuántas cosas está haciendo la app ahora mismo
//
//  Cuenta lo que se perdería si la app se cerrara: órdenes al backend sin contestar, instalaciones de programas y
//  vídeos a medio exportar. Lo consulta la actualización de Brida antes de reiniciarla.
//

import Foundation
import Synchronization

public enum TrabajoPropioBrida {
    private static let cuenta = Mutex(0)

    public static var hay: Bool { cuenta.withLock { $0 > 0 } }

    public static func empieza() { cuenta.withLock { $0 += 1 } }
    public static func acaba() { cuenta.withLock { $0 -= 1 } }
}
