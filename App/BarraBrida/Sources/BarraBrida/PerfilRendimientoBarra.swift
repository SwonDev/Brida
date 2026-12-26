//
//  PerfilRendimientoBarra.swift — perfil de rendimiento activo, leído sin lanzar procesos
//
//  El backend escribe `perfil-rendimiento.json` en la carpeta de estado (la aislada de la copia de
//  pruebas cuando la hay: ver `RutasBarra`). Sin archivo, el perfil es Equilibrado (el de siempre);
//  si el archivo existe y no se puede leer o nombra un perfil desconocido, la barra lo dice con
//  «Sin datos» en vez de fingir que todo está en Equilibrado.
//

import Foundation
import GestorModelosCore

public enum PerfilRendimientoBarra {
    public static var sinDatos: String { TextosZona02e.t("barra.perfil.sin-datos") }

    /// La clave del perfil activo; nil si no hay archivo o no se entiende, que vale como Equilibrado.
    static func activo(_ url: URL) -> String? {
        (JSONBarra.leer(url) as? [String: Any]).flatMap { JSONBarra.texto($0["perfil"]) }
    }

    public static func nombre(_ url: URL) -> String {
        guard FileManager.default.fileExists(atPath: url.path) else { return TextosZona02e.t("barra.perfil.equilibrado") }
        guard let datos = try? Data(contentsOf: url),
              let objeto = try? JSONSerialization.jsonObject(with: datos) as? [String: Any],
              let perfil = objeto["perfil"] as? String else { return sinDatos }
        switch perfil {
        case "economico": return TextosZona02e.t("barra.perfil.economico")
        case "maximo": return TextosZona02e.t("barra.perfil.maximo")
        case "equilibrado": return TextosZona02e.t("barra.perfil.equilibrado")
        default: return sinDatos
        }
    }
}
