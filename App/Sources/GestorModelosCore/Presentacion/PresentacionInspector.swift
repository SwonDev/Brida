//
//  PresentacionInspector.swift — valores del inspector en lenguaje de usuario
//
//  El backend publica valores de configuración en crudo («auto», «on»). El inspector
//  los muestra con su significado; un valor desconocido se conserva tal cual, sin inventar.
//

import Foundation

public enum PresentacionInspector {
    /// Modo de razonamiento: «auto» → «Automático», «on»/«off» → «Activado»/«Desactivado».
    public static func razonamiento(_ bruto: String?) -> String {
        guard let bruto = bruto?.trimmingCharacters(in: .whitespacesAndNewlines), !bruto.isEmpty else {
            return TextosZona02e.t("barra.memoria.presion.sin-dato")
        }
        switch bruto.lowercased() {
        case "auto": return TextosZona02e.t("core.presentacion-inspector.automatico")
        case "on", "true", "sí", "si": return TextosZona02e.t("barra.razonamiento.activado")
        case "off", "false", "no": return TextosZona02e.t("core.presentacion-inspector.desactivado")
        default: return bruto
        }
    }
}
