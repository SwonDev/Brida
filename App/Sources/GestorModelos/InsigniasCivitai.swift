//
//  InsigniasCivitai.swift — «Actualización» y «Acceso anticipado»
//
//  La tarjeta y la ficha comparten el mismo criterio: se pinta la insignia solo
//  con el valor declarado por `explorar`. `nil` no se convierte en «No» ni el
//  hash se deduce en la app: quien cruza el hash es el backend y lo publica en
//  `actualizacion_disponible`. Aquí solo se explica y se enlaza al plan de
//  `planificar`, que se confirma siempre en Descargas.
//

import Foundation
import GestorModelosCore

public enum InsigniasCivitai {
    /// Civitai llama `MODEL` o `Checkpoint` a un modelo completo; se dice «modelo» solo al
    /// presentarlo y el valor original sigue intacto para contratos y decisiones.
    public static func etiquetaTipo(_ valor: String, locale: Locale = IdiomaApp.localeActiva) -> String {
        guard ["model", "checkpoint"].contains(valor.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        else { return valor }
        return TextosZona02e.t("core.civitai.tipo-modelo", locale: locale)
    }

    /// Solo el `true` declarado pinta insignia; `nil`/`false` no inventan estado.
    public static func tieneActualizacion(_ item: ItemCatalogo) -> Bool {
        item.actualizacionDisponible == true
    }

    public static func tieneAccesoAnticipado(_ item: ItemCatalogo) -> Bool {
        item.accesoAnticipado == true
    }

    /// «hasta dd/mm/aa» cuando la fecha existe; sin fecha no se promete plazo.
    public static func accesoAnticipadoDetalle(_ item: ItemCatalogo) -> String? {
        guard tieneAccesoAnticipado(item), let hasta = item.accesoAnticipadoHasta,
              FormatoNumeros.parsearFecha(hasta) != nil else { return nil }
        return TextosZona02b.texto("zona02b.insigniascivitaiswift.001", [String(describing: (FormatoNumeros.fecha(texto: hasta)))])
    }

    /// Resumen para VoiceOver y para la fila de la ficha.
    public static func resumenActualizacion(_ item: ItemCatalogo) -> String {
        guard tieneActualizacion(item) else { return TextosZona02b.texto("zona02b.insigniascivitaiswift.002") }
        if let instalada = versionInstalada(item) {
            return TextosZona02b.texto("zona02b.insigniascivitaiswift.003", [String(describing: (instalada))])
        }
        return TextosZona02b.texto("zona02b.insigniascivitaiswift.004")
    }

    /// Nombre de la versión que ya está en la biblioteca, si `limpieza` lo
    /// declara.
    public static func versionInstalada(_ item: ItemCatalogo) -> String? {
        guard item.instaladoItem == true else { return nil }
        let instalada = item.versionesCivitai.first { $0.instalado == true }
        return instalada.map { VersionesCivitai.titulo($0) }
    }

    /// La versión a la que apunta el aviso de actualización: solo existe cuando
    /// `explorar` declaró `actualizacion_disponible`, y es la primera no
    /// instalada.
    public static func versionDisponible(_ item: ItemCatalogo) -> VersionCivitai? {
        guard item.actualizacionDisponible == true else { return nil }
        return item.versionesCivitai.first { $0.instalado != true }
    }
}
