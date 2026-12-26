//
//  PresentacionInstancia.swift — una sola fuente para el estado visible de un harness
//
//  La insignia de cada fila y el resumen de la cabecera salen de esta misma
//  clasificación: una instancia «Ocupada» está en marcha y cuenta como activa,
//  pero «desconocido» se dice «sin confirmar», nunca «activa» ni «inactiva».
//

import Foundation

public enum PresentacionInstancia: Sendable, Equatable {
    case ocupado
    case activo
    case inactivo
    case sinConfirmar
}

extension InstanciaHarness {
    /// Estado que se pinta en la fila. `trabajando == true` manda sobre `estado`.
    public var presentacion: PresentacionInstancia {
        if trabajando == true { return .ocupado }
        switch estado {
        case .activo: return .activo
        case .inactivo: return .inactivo
        case .desconocido: return .sinConfirmar
        }
    }

    /// Activa = en marcha (insignia «Activo» u «Ocupado»).
    public var cuentaComoActiva: Bool {
        presentacion == .activo || presentacion == .ocupado
    }
}

extension InstanciaHarness {
    /// Procedencia de la última actividad; nil si el backend no la informa.
    public var procedenciaActividad: String? {
        switch actividadFuente {
        case "peticion": return FormatoNumeros.textoCatalogo("harnesses.actividad.peticion")
        case "en_curso": return FormatoNumeros.textoCatalogo("harnesses.actividad.en-curso")
        case "gestor": return FormatoNumeros.textoCatalogo("harnesses.actividad.gestor")
        default: return nil
        }
    }
}

public enum ResumenHarnesses {
    /// «6 instancias · 0 activas confirmadas · 6 sin confirmar». Cuenta
    /// explícitamente los desconocidos para no leer cero confirmaciones como
    /// cero procesos en marcha.
    public static func texto(_ instancias: [InstanciaHarness], locale: Locale = IdiomaApp.localeActiva) -> String {
        let activas = instancias.filter(\.cuentaComoActiva).count
        let sinConfirmar = instancias.filter { $0.presentacion == .sinConfirmar }.count
        let inactivas = instancias.filter { $0.presentacion == .inactivo }.count
        func parte(_ clave: String, _ cantidad: Int) -> String {
            String(format: FormatoNumeros.textoCatalogo("harnesses.resumen." + clave, locale: locale), locale: locale,
                   arguments: [FormatoNumeros.entero(cantidad, locale: locale) as NSString])
        }
        var partes = [
            parte(instancias.count == 1 ? "instancias.uno" : "instancias.otros", instancias.count),
            parte(activas == 1 ? "activas.uno" : "activas.otros", activas),
            parte("sin-confirmar", sinConfirmar),
        ]
        if inactivas > 0 { partes.append(parte(inactivas == 1 ? "inactivas.uno" : "inactivas.otros", inactivas)) }
        return partes.joined(separator: " · ")
    }
}
