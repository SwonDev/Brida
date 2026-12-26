//
//  AccionesWidgetBrida.swift — acciones del widget: abrir la última generación y las descargas
//
//  Cada acción abre la sección correspondiente de Brida por el mismo enlace
//  `brida://` que usa el resto de la app (`EnlaceBrida`), así que el widget no
//  duplica ninguna lógica de la app principal.
//

import AppIntents
import Foundation

struct AbrirUltimaGeneracionWidgetIntent: AppIntent {
    static let title: LocalizedStringResource = "Abrir la última generación"
    static let description = IntentDescription("Abre en la galería de Brida la generación más reciente.")

    /// Usa el id publicado por Brida en la instantánea; sin id abre la galería.
    func perform() async throws -> some IntentResult & OpensIntent {
        let ultima = AlmacenEstadoWidgetBrida.leer(AlmacenEstadoWidgetBrida.urlEstadoEnContenedorActual())?
            .ultimaGeneracion
        let url = ultima.flatMap { EnlaceGeneracionBrida.url(jobId: $0) }
            ?? URL(string: "brida://seccion/galeria")!
        return .result(opensIntent: OpenURLIntent(url))
    }
}

struct AbrirDescargasWidgetIntent: AppIntent {
    static let title: LocalizedStringResource = "Abrir descargas"
    static let description = IntentDescription("Abre la sección de descargas de Brida.")

    func perform() async throws -> some IntentResult & OpensIntent {
        .result(opensIntent: OpenURLIntent(URL(string: "brida://seccion/descargas")!))
    }
}
