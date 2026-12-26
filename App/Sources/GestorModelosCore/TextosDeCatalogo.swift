//
//  TextosDeCatalogo.swift — el texto de un catálogo en el idioma pedido, sin volver a buscarlo en disco
//
//  Buscar la carpeta `.lproj` y abrir su `Bundle` cuesta más que traducir, y se hacía en cada texto de la interfaz: una
//  pantalla pide miles. El paquete de cada idioma no cambia mientras la app está abierta, así que se busca una vez.
//

import Foundation
import Synchronization

public enum TextosDeCatalogo {
    private struct Clave: Hashable {
        let modulo: ObjectIdentifier
        let codigo: String
    }

    private static let paquetes = Mutex<[Clave: Bundle]>([:])

    /// `clave` de `tabla` en el idioma de `locale`, o `valor` si el catálogo no la tiene.
    public static func texto(_ clave: String, valor: String, tabla: String, en modulo: Bundle, locale: Locale) -> String {
        let codigo = IdiomaApp.codigoCatalogo(for: locale)
        let paquete = paquetes.withLock { guardados in
            let buscada = Clave(modulo: ObjectIdentifier(modulo), codigo: codigo)
            if let guardado = guardados[buscada] { return guardado }
            // Sin carpeta de ese idioma responde el propio módulo, con el suyo.
            let hallado = modulo.path(forResource: codigo, ofType: "lproj").flatMap(Bundle.init(path:)) ?? modulo
            guardados[buscada] = hallado
            return hallado
        }
        return paquete.localizedString(forKey: clave, value: valor, table: tabla)
    }
}
