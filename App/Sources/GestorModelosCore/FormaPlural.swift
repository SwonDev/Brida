//
//  FormaPlural.swift — «{modelo|modelos}» según la cifra que lo acompaña
//
//  Una frase puede llevar varias cuentas («1 entrada · 3 salidas»): cada grupo mira el argumento que tiene
//  delante o, si va al principio de la frase, el primero que le sigue. «{2:Sigue|Siguen}» dice cuál mirar.
//

import Foundation
import Synchronization

public enum FormaPlural {
    private enum Trozo: Sendable {
        case texto(String)
        /// `cual` es el argumento que decide, contando desde uno.
        case grupo(cual: Int, uno: String, varios: String)
    }

    /// Las plantillas ya leídas: hay unos cientos, y una lista pide las mismas en cada fila que aparece.
    private static let leidas = Mutex<[String: [Trozo]]>([:])

    /// La plantilla con cada grupo resuelto; los `%@` se quedan para quien la rellena.
    public static func elegir(_ plantilla: String, _ argumentos: [String]) -> String {
        guard plantilla.contains("{"), !argumentos.isEmpty else { return plantilla }
        let trozos = leidas.withLock { guardadas in
            if let guardada = guardadas[plantilla] { return guardada }
            let nueva = leer(plantilla)
            guardadas[plantilla] = nueva
            return nueva
        }
        return trozos.reduce(into: "") { frase, trozo in
            switch trozo {
            case let .texto(texto): frase += texto
            case let .grupo(cual, uno, varios):
                frase += argumentos[min(cual, argumentos.count) - 1] == "1" ? uno : varios
            }
        }
    }

    private static func leer(_ plantilla: String) -> [Trozo] {
        var vistos = 0
        var trozos: [Trozo] = []
        var desde = plantilla.startIndex
        for hallado in plantilla.matches(of: #/%(?:(?<posicion>\d)\$)?@|\{(?:(?<cual>\d):)?(?<uno>[^{}|]*)\|(?<varios>[^{}|]*)\}/#) {
            if let uno = hallado.uno, let varios = hallado.varios {
                trozos.append(.texto(String(plantilla[desde..<hallado.range.lowerBound])))
                trozos.append(.grupo(cual: max(hallado.cual.flatMap { Int($0) } ?? vistos, 1),
                                     uno: String(uno), varios: String(varios)))
                desde = hallado.range.upperBound
            } else {
                vistos = hallado.posicion.flatMap { Int($0) } ?? vistos + 1
            }
        }
        trozos.append(.texto(String(plantilla[desde...])))
        return trozos
    }
}
