//
//  VistaUso+Aviso.swift — textos fijos de la exportación de Uso
//
//  Los mensajes de cancelación, guardado y fallo tienen una forma única: la vista
//  no los reparte inline y una prueba puede fijarlos. Ningún fallo queda en silencio.
//

import Foundation

enum AvisoExportacionUso {
    static func cancelado() -> String {
        TextosZona02d.t("uso.aviso.cancelado")
    }

    static func guardado(_ url: URL) -> String {
        TextosZona02d.t("uso.aviso.guardado", url.lastPathComponent)
    }

    static func noEscrito(_ error: Error) -> String {
        TextosZona02d.t("uso.aviso.no-escrito", ErrorLegible.causaEnFrase(error))
    }

    static func preparacion(_ error: Error) -> String {
        TextosZona02d.t("uso.aviso.preparacion", ErrorLegible.causaEnFrase(error))
    }
}
