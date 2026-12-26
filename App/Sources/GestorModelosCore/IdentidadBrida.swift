//
//  IdentidadBrida.swift — cómo se llama esta Brida y todo lo que cuelga de su identificador
//
//  `empaquetar.sh` sella el identificador base en el Info.plist de la app y de su ayudante (`BridaIdentificador`). Es
//  el base, no el del paquete: una copia de pruebas o de capturas lleva el mismo base y otro bundle id, así que no
//  puede pasar por la instalada. Es el mismo valor que leen `identidad.py` y `identidad.rs`.
//

import Foundation

public enum IdentidadBrida {
    /// El del proyecto: vale fuera de un paquete (pruebas, `swift run`) y cuando se empaqueta sin elegir otro.
    public static let porOmision = "dev.swon.brida"
    public static let clavePlist = "BridaIdentificador"

    /// Bundle id de la app instalada.
    public static let aplicacion = base(info: Bundle.main.infoDictionary ?? [:])
    /// Bundle id del ayudante de la barra que viaja dentro de la app instalada.
    public static let ayudante = "\(aplicacion).barra"
    /// Bundle id de la primera ranura de pruebas y prefijo de las demás (`….pruebas.N`).
    public static let pruebas = "\(aplicacion).pruebas"
    /// Prefijo de los bundles de captura (`….capturas-<sufijo>`).
    public static let prefijoCapturas = "\(aplicacion).capturas-"

    static func base(info: [String: Any]) -> String {
        guard let declarado = info[clavePlist] as? String, esValido(declarado) else { return porOmision }
        return declarado
    }

    private static func esValido(_ identificador: String) -> Bool {
        let partes = identificador.split(separator: ".", omittingEmptySubsequences: false)
        return partes.count > 1 && partes.allSatisfy { parte in
            !parte.isEmpty && parte.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }
}
