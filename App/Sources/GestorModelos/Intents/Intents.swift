//
//  Intents.swift — nuevas acciones de Atajos para macOS
//
//  Nuevo chat, generar una imagen, pausar y reanudar descargas, y estado de
//  memoria. Todas devuelven un diálogo en español y declaran si abren la app o
//  trabajan en segundo plano. La generación usa el Estudio compartido; las
//  descargas usan la misma cola y los mismos verbos que la sección Descargas.
//

import AppIntents
import Foundation
import GestorModelosCore
import UniformTypeIdentifiers

// MARK: - Nuevo chat

struct NuevoChatIntents: AppIntent {
    static let title: LocalizedStringResource = .init("Nuevo chat", table: "Intents")
    static let description = IntentDescription(
        LocalizedStringResource("Crea una conversación vacía en el Asistente de Brida y la abre.", table: "Intents"))
    static var openAppWhenRun: Bool { true }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let resultado = await EntornoIntentsBrida.nuevoChat()
        return .result(dialog: IntentDialog(stringLiteral: resultado.dialogo))
    }
}

// MARK: - Trabajar

struct TrabajarConModeloIntents: AppIntent {
    static let title: LocalizedStringResource = .init("Trabajar con un modelo", table: "Intents")
    static let description = IntentDescription(
        LocalizedStringResource("Abre Trabajar en Brida con el modelo, la carpeta y el encargo que digas. No empieza solo: lo empiezas tú.", table: "Intents"))
    static var openAppWhenRun: Bool { true }

    @Parameter(title: LocalizedStringResource("Modelo", table: "Intents"), description: LocalizedStringResource("Modelo del inventario de Brida", table: "Intents"))
    var modelo: ModeloAppEntity?

    @Parameter(title: LocalizedStringResource("Carpeta", table: "Intents"), description: LocalizedStringResource("Dónde va a trabajar", table: "Intents"),
               supportedContentTypes: [.folder])
    var carpeta: IntentFile?

    @Parameter(title: LocalizedStringResource("Encargo", table: "Intents"), description: LocalizedStringResource("Qué quieres que haga", table: "Intents"))
    var encargo: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Trabajar con \(\.$modelo) en \(\.$carpeta): \(\.$encargo)", table: "Intents")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard await EntornoIntentsBrida.trabajar(modelo: modelo?.id, carpeta: carpeta?.fileURL, encargo: encargo ?? "") else {
            throw ErrorIntentsBrida.sinTrabajar
        }
        return .result(dialog: IntentDialog(stringLiteral: TextosZona02c.t("trabajar.atajo.hecho")))
    }
}

// MARK: - Generar una imagen

struct GenerarImagenIntents: AppIntent {
    static let title: LocalizedStringResource = .init("Generar una imagen", table: "Intents")
    static let description = IntentDescription(
        LocalizedStringResource("Genera una imagen con el prompt indicado usando el Estudio de Brida, su guardia de memoria y su plantilla real.", table: "Intents"))
    static var openAppWhenRun: Bool { true }

    @Parameter(title: LocalizedStringResource("Prompt", table: "Intents"), description: LocalizedStringResource("Qué quieres generar", table: "Intents"))
    var prompt: String

    static var parameterSummary: some ParameterSummary {
        Summary("Generar una imagen con \(\.$prompt)", table: "Intents")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let texto: String
        switch PromptGeneracionIntentsBrida.normalizar(prompt) {
        case .success(let limpio):
            texto = limpio
        case .failure(let error):
            throw error
        }
        let resultado = await EntornoIntentsBrida.generar(prompt: texto)
        return .result(dialog: IntentDialog(stringLiteral: resultado.dialogo))
    }
}

// MARK: - Descargas

struct PausarDescargasIntents: AppIntent {
    static let title: LocalizedStringResource = .init("Pausar descargas", table: "Intents")
    static let description = IntentDescription(
        LocalizedStringResource("Pausa todas las descargas activas de Brida. No cancela ni borra ninguna.", table: "Intents"))
    static var openAppWhenRun: Bool { false }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let resultado = await EntornoIntentsBrida.pausarDescargas()
        return .result(dialog: IntentDialog(stringLiteral: resultado.dialogo))
    }
}

struct ReanudarDescargasIntents: AppIntent {
    static let title: LocalizedStringResource = .init("Reanudar descargas", table: "Intents")
    static let description = IntentDescription(
        LocalizedStringResource("Reanuda las descargas que están en pausa en Brida.", table: "Intents"))
    static var openAppWhenRun: Bool { false }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let resultado = await EntornoIntentsBrida.reanudarDescargas()
        return .result(dialog: IntentDialog(stringLiteral: resultado.dialogo))
    }
}

// MARK: - Estado de memoria

struct EstadoMemoriaIntents: AppIntent {
    static let title: LocalizedStringResource = .init("Estado de memoria", table: "Intents")
    static let description = IntentDescription(
        LocalizedStringResource("Devuelve los modelos cargados y la memoria en uso de Brida, sin cargar ni quitar nada.", table: "Intents"))
    static var openAppWhenRun: Bool { false }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let estado = await EntornoIntentsBrida.estadoMemoria()
        return .result(dialog: IntentDialog(stringLiteral: estado.dialogo))
    }
}
