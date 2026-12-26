//
//  TablasGamma.swift — leer y escribir la tabla gamma de una pantalla
//

import CoreGraphics

struct TablaGamma: Equatable, Sendable {
    var rojo: [CGGammaValue]
    var verde: [CGGammaValue]
    var azul: [CGGammaValue]

    /// La misma tabla con menos luz. No se recorta: la de una pantalla con más rango pasa de 1 y tiene que volver igual.
    func por(_ factor: Double) -> TablaGamma {
        let f = CGGammaValue(factor)
        return TablaGamma(rojo: rojo.map { $0 * f }, verde: verde.map { $0 * f }, azul: azul.map { $0 * f })
    }

    /// Si es la misma salvo el redondeo de la pantalla. Un escalón de Brida cambia diez veces más.
    func esCasi(_ otra: TablaGamma) -> Bool {
        func cerca(_ a: [CGGammaValue], _ b: [CGGammaValue]) -> Bool {
            a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < 0.005 }
        }
        return cerca(rojo, otra.rojo) && cerca(verde, otra.verde) && cerca(azul, otra.azul)
    }
}

@MainActor
protocol TablasGamma {
    func leer(_ pantalla: CGDirectDisplayID) -> TablaGamma?
    func escribir(_ pantalla: CGDirectDisplayID, _ tabla: TablaGamma) -> Bool
    /// Devuelve todas las pantallas a la tabla de su perfil de color.
    func restaurarPerfiles()
}

@MainActor
struct TablasGammaMac: TablasGamma {
    func leer(_ pantalla: CGDirectDisplayID) -> TablaGamma? {
        let capacidad = Int(CGDisplayGammaTableCapacity(pantalla))
        guard capacidad > 0 else { return nil }
        var rojo = [CGGammaValue](repeating: 0, count: capacidad)
        var verde = rojo, azul = rojo
        var muestras: UInt32 = 0
        let error = CGGetDisplayTransferByTable(pantalla, UInt32(capacidad), &rojo, &verde, &azul, &muestras)
        guard error == .success, muestras > 0 else { return nil }
        let n = Int(muestras)
        return TablaGamma(rojo: Array(rojo.prefix(n)), verde: Array(verde.prefix(n)), azul: Array(azul.prefix(n)))
    }

    func escribir(_ pantalla: CGDirectDisplayID, _ tabla: TablaGamma) -> Bool {
        CGSetDisplayTransferByTable(pantalla, UInt32(tabla.rojo.count), tabla.rojo, tabla.verde, tabla.azul) == .success
    }

    func restaurarPerfiles() { CGDisplayRestoreColorSyncSettings() }
}
