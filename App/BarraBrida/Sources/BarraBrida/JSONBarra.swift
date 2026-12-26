//
//  JSONBarra.swift — lectura tolerante de los JSON del gestor
//
//  Los archivos de estado son del backend y cambian de forma aditiva. Aquí no
//  se fuerza un contrato: cada campo se lee si está y, si no, se usa el valor
//  neutro. Un archivo ausente nunca hace fallar la pasada.
//

import CoreFoundation
import Foundation
import GestorModelosCore

enum JSONBarra {
    static func objeto(_ valor: Any?) -> [String: Any]? {
        valor as? [String: Any]
    }

    static func lista(_ valor: Any?) -> [Any]? {
        valor as? [Any]
    }

    static func listaObjetos(_ valor: Any?) -> [[String: Any]]? {
        (valor as? [Any])?.compactMap { $0 as? [String: Any] }
    }

    static func texto(_ valor: Any?) -> String? {
        if let texto = valor as? String { return texto }
        return nil
    }

    static func entero(_ valor: Any?) -> Int? {
        guard let numero = valor as? NSNumber, !esBooleano(numero) else { return nil }
        return numero.intValue
    }

    static func entero64(_ valor: Any?) -> Int64? {
        guard let numero = valor as? NSNumber, !esBooleano(numero) else { return nil }
        return numero.int64Value
    }

    static func doble(_ valor: Any?) -> Double? {
        guard let numero = valor as? NSNumber, !esBooleano(numero) else { return nil }
        let valor = numero.doubleValue
        return valor.isFinite ? valor : nil
    }

    static func booleano(_ valor: Any?) -> Bool? {
        guard let numero = valor as? NSNumber, esBooleano(numero) else { return nil }
        return numero.boolValue
    }

    private static func esBooleano(_ numero: NSNumber) -> Bool {
        CFGetTypeID(numero) == CFBooleanGetTypeID()
    }

    static func fecha(_ valor: Any?) -> Date? {
        if let segundos = doble(valor), segundos > 1_000_000_000 {
            return Date(timeIntervalSince1970: segundos)
        }
        if let texto = texto(valor), let fecha = FormatoNumeros.parsearFecha(texto) {
            return fecha
        }
        return nil
    }

    static func leer(_ url: URL) -> Any? {
        // El estado puede vivir en un volumen de red; si su host no responde, no se abre.
        guard AccesoMontajes.compartido.rutaAccesible(url.path),
              let datos = try? Data(contentsOf: url) else { return nil }
        return try? JSONSerialization.jsonObject(with: datos)
    }
}
