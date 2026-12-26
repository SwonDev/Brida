//
//  ConteoAvisosBrida.swift — una sola cifra de avisos pendientes
//
//  Inicio, Actividad y la barra muestran el mismo número para el mismo hecho:
//  los avisos vivos del vigilante que piden atención (`aviso` y `error`). Los
//  `info` son historial y no cuentan. La regla vive aquí, no en cada vista, para
//  que no pueda divergir.
//

import Foundation

public enum ConteoAvisosBrida {
    /// Avisos con severidad `aviso` o `error`. Un `info` es historial.
    public static func pendientes(_ avisos: [AvisoVigilante]) -> Int {
        avisos.filter { $0.severidad != .info }.count
    }

    /// La misma regla sobre las severidades del archivo del vigilante que lee la barra.
    public static func pendientes(severidades: [String]) -> Int {
        severidades.filter {
            let valor = $0.lowercased()
            return valor == "aviso" || valor == "error"
        }.count
    }

    /// Sin lectura del vigilante no hay cifra: `nil` no es lo mismo que cero.
    public static func pendientes(_ vigilante: DatosVigilante?) -> Int? {
        guard let vigilante else { return nil }
        return pendientes(vigilante.avisosDetallados)
    }

    /// Texto único para la cifra: la misma en Inicio, Actividad y la barra.
    public static func texto(_ vigilante: DatosVigilante?) -> String {
        guard let pendientes = pendientes(vigilante) else { return TextosZona02e.t("core.conteo-avisos-brida.sin-lectura") }
        return pendientes == 1 ? TextosZona02e.t("barra.salud.aviso-uno") : TextosZona02e.t("barra.salud.avisos", pendientes)
    }
}
