//
//  IntentsBrida.swift — App Intents, entidades y frases en español
//
//  Intenciones base: estado, cargar o descargar modelo (guardia de memoria y
//  relevo a la ficha), ejecutar benchmark y abrir sección o modelo. Las demás
//  viven en Intents.swift. La entidad `ModeloAppEntity` se indexa en
//  Spotlight cuando el sistema ingiere los metadatos; la descubribilidad en
//  Atajos depende de la firma Developer ID, no de este código.
//

import AppIntents
import CoreSpotlight
import Foundation
import GestorModelosCore

/// Errores visibles de una intención. Nunca incluyen rutas ni credenciales.
nonisolated enum ErrorIntentsBrida: Error, LocalizedError {
    case destinoInvalido(String)
    case sinModelo
    case sinTrabajar

    var errorDescription: String? {
        switch self {
        case .destinoInvalido(let destino):
            return TextosZona02b.texto("zona02b.intentsintentsbridaswift.001", [String(describing: (destino))])
        case .sinModelo:
            return TextosZona02b.texto("zona02b.intentsintentsbridaswift.002")
        case .sinTrabajar:
            return TextosZona02c.t("trabajar.atajo.no-disponible")
        }
    }
}

// MARK: - Entidades y consultas

nonisolated struct SeccionAppEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: LocalizedStringResource("Sección de Brida", table: "Intents"))
    static let defaultQuery = SeccionEntidadConsulta()

    let id: String
    let titulo: String

    init(_ seccion: SeccionIntentsBrida) {
        self.id = seccion.id
        self.titulo = seccion.titulo
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(titulo)")
    }

    var destino: DestinoIntentsBrida { .seccion(id) }
}

nonisolated struct SeccionEntidadConsulta: EntityQuery {
    var anteriores = NombresAnteriores.deEstaApp

    func entities(for identifiers: [String]) async throws -> [SeccionAppEntity] {
        let secciones = await MainActor.run { EntornoIntentsBrida.secciones }
        let vigentes = Set(identifiers.map(anteriores.seccionVigente))
        return secciones.filter { vigentes.contains($0.id) }.map(SeccionAppEntity.init)
    }

    func suggestedEntities() async throws -> [SeccionAppEntity] {
        let secciones = await MainActor.run { EntornoIntentsBrida.secciones }
        return secciones.map(SeccionAppEntity.init)
    }
}

/// Modelo del inventario como `AppEntity` e `IndexedEntity` de Spotlight.
nonisolated struct ModeloAppEntity: AppEntity, IndexedEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: LocalizedStringResource("Modelo de Brida", table: "Intents"))
    static let defaultQuery = ModeloEntidadConsulta()

    let id: String
    let nombre: String
    let detalle: String

    init(_ modelo: ModeloIntentsBrida) {
        self.id = modelo.id
        self.nombre = modelo.nombre
        self.detalle = modelo.descripcion
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(nombre)", subtitle: "\(detalle)")
    }

    /// Atributos de Spotlight: solo nombre, estado/motor e id. Sin rutas.
    var attributeSet: CSSearchableItemAttributeSet {
        let atributos = CSSearchableItemAttributeSet(contentType: .content)
        atributos.title = nombre
        atributos.contentDescription = detalle
        atributos.keywords = ["Brida", "modelo", nombre, id]
        atributos.identifier = id
        return atributos
    }
}

nonisolated struct ModeloEntidadConsulta: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [ModeloAppEntity] {
        let modelos = await MainActor.run { EntornoIntentsBrida.modelos }
        return modelos.filter { identifiers.contains($0.id) }.map(ModeloAppEntity.init)
    }

    func suggestedEntities() async throws -> [ModeloAppEntity] {
        let modelos = await MainActor.run { EntornoIntentsBrida.modelos }
        return modelos.prefix(24).map(ModeloAppEntity.init)
    }
}

// MARK: - Intenciones

struct EstadoDeBridaIntents: AppIntent {
    static let title: LocalizedStringResource = .init("Estado de Brida", table: "Intents")
    static let description = IntentDescription(
        LocalizedStringResource("Devuelve el estado de Brida: modelo cargado, memoria en uso y avisos pendientes.", table: "Intents"))
    static var openAppWhenRun: Bool { false }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let estado = await MainActor.run { EntornoIntentsBrida.estado() }
        return .result(dialog: IntentDialog(stringLiteral: estado.dialogo))
    }
}

struct CargarModeloIntents: AppIntent {
    static let title: LocalizedStringResource = .init("Cargar un modelo o quitarlo de la memoria", table: "Intents")
    static let description = IntentDescription(
        LocalizedStringResource("Consulta la guardia de memoria y abre la ficha del modelo para cargarlo, actualizarlo o quitarlo de la memoria con la confirmación firmada de Brida.", table: "Intents"))
    static var openAppWhenRun: Bool { true }

    @Parameter(title: LocalizedStringResource("Modelo", table: "Intents"), description: LocalizedStringResource("Modelo del inventario de Brida", table: "Intents"))
    var modelo: ModeloAppEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Cargar \(\.$modelo)", table: "Intents")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let veredicto = await Self.resolver(modeloID: modelo.id)
        await MainActor.run { EntornoIntentsBrida.abrir(.modelo(modelo.id)) }
        return .result(dialog: IntentDialog(stringLiteral: veredicto.dialogo
            + TextosZona02b.texto("zona02b.intentsintentsbridaswift.011")))
    }

    /// Único camino de la intención: consulta la guardia y no ejecuta carga.
    static func resolver(modeloID: String) async -> VeredictoIntentsBrida {
        await EntornoIntentsBrida.guardia(modeloID: modeloID)
    }
}

struct EjecutarBenchmarkIntents: AppIntent {
    static let title: LocalizedStringResource = .init("Ejecutar benchmark", table: "Intents")
    static let description = IntentDescription(
        LocalizedStringResource("Pide confirmación y abre Brida para ejecutar el benchmark con su flujo verificado.", table: "Intents"))
    static var openAppWhenRun: Bool { true }

    @Parameter(title: LocalizedStringResource("Modelo", table: "Intents"), description: LocalizedStringResource("Modelo del inventario de Brida", table: "Intents"))
    var modelo: ModeloAppEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Ejecutar el benchmark de \(\.$modelo)", table: "Intents")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let resultado = await EntornoIntentsBrida.benchmark(modeloID: modelo.id)
        try await requestConfirmation(
            conditions: [],
            actionName: .continue,
            dialog: IntentDialog(stringLiteral: TextosZona02b.texto("zona02b.intentsintentsbridaswift.014", [String(describing: (modelo.nombre)), String(describing: (resultado.resumen))])))
        await MainActor.run { EntornoIntentsBrida.abrir(.seccion("motores")) }
        return .result(dialog: IntentDialog(stringLiteral: TextosZona02b.texto("zona02b.intentsintentsbridaswift.015")))
    }
}

struct AbrirSeccionIntents: AppIntent {
    static let title: LocalizedStringResource = .init("Abrir sección", table: "Intents")
    static let description = IntentDescription(LocalizedStringResource("Abre una sección de Brida.", table: "Intents"))
    static var openAppWhenRun: Bool { true }

    @Parameter(title: LocalizedStringResource("Sección", table: "Intents"), description: LocalizedStringResource("Sección de la barra lateral de Brida", table: "Intents"))
    var seccion: SeccionAppEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Abrir \(\.$seccion) en Brida", table: "Intents")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let url = await MainActor.run(body: { seccion.destino.url }) else {
            throw ErrorIntentsBrida.destinoInvalido(seccion.id)
        }
        await MainActor.run { EntornoIntentsBrida.abrir(seccion.destino) }
        return .result(dialog: IntentDialog(stringLiteral: TextosZona02b.texto("zona02b.intentsintentsbridaswift.020", [String(describing: (seccion.titulo)), String(describing: (url.absoluteString))])))
    }
}

struct AbrirModeloIntents: AppIntent {
    static let title: LocalizedStringResource = .init("Abrir modelo", table: "Intents")
    static let description = IntentDescription(LocalizedStringResource("Abre la ficha de un modelo del inventario de Brida.", table: "Intents"))
    static var openAppWhenRun: Bool { true }

    @Parameter(title: LocalizedStringResource("Modelo", table: "Intents"), description: LocalizedStringResource("Modelo del inventario de Brida", table: "Intents"))
    var modelo: ModeloAppEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Abrir la ficha de \(\.$modelo)", table: "Intents")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let destino = DestinoIntentsBrida.modelo(modelo.id)
        guard await MainActor.run(body: { destino.url != nil }) else {
            throw ErrorIntentsBrida.destinoInvalido(modelo.id)
        }
        await MainActor.run { EntornoIntentsBrida.abrir(destino) }
        return .result(dialog: IntentDialog(stringLiteral: TextosZona02b.texto("zona02b.intentsintentsbridaswift.023", [String(describing: (modelo.nombre))])))
    }
}

// MARK: - Atajos

/// Frases en español de Atajos. El nombre de la app aparece en cada atajo,
/// como exige AppShortcutsProvider.
#if !BRIDA_PRUEBAS
struct AtajosBridaAppShortcuts: AppShortcutsProvider {
    /// Diez atajos: el máximo que admite el sistema. Cualquier otra intención
    /// futura sigue disponible en la app Atajos aunque no tenga frase.
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: EstadoDeBridaIntents(),
                    phrases: ["¿Cómo está \(.applicationName)?", "Estado de Brida en \(.applicationName)"],
                    shortTitle: LocalizedStringResource("Estado de Brida", table: "Intents"),
                    systemImageName: "cpu")
        AppShortcut(intent: CargarModeloIntents(),
                    phrases: ["Cargar \(\.$modelo) en \(.applicationName)"],
                    shortTitle: LocalizedStringResource("Cargar modelo", table: "Intents"),
                    systemImageName: "shippingbox")
        AppShortcut(intent: EjecutarBenchmarkIntents(),
                    phrases: ["Ejecutar el benchmark de \(\.$modelo) en \(.applicationName)"],
                    shortTitle: LocalizedStringResource("Ejecutar benchmark", table: "Intents"),
                    systemImageName: "gauge")
        AppShortcut(intent: AbrirSeccionIntents(),
                    phrases: ["Abrir una sección en \(.applicationName)"],
                    shortTitle: LocalizedStringResource("Abrir sección", table: "Intents"),
                    systemImageName: "sidebar.left")
        AppShortcut(intent: AbrirModeloIntents(),
                    phrases: ["Abrir un modelo en \(.applicationName)"],
                    shortTitle: LocalizedStringResource("Abrir modelo", table: "Intents"),
                    systemImageName: "doc.text.magnifyingglass")
        AppShortcut(intent: NuevoChatIntents(),
                    phrases: ["Nuevo chat en \(.applicationName)",
                              "Empezar una conversación en \(.applicationName)"],
                    shortTitle: LocalizedStringResource("Nuevo chat", table: "Intents"),
                    systemImageName: "message")
        AppShortcut(intent: GenerarImagenIntents(),
                    phrases: ["Generar una imagen en \(.applicationName)"],
                    shortTitle: LocalizedStringResource("Generar imagen", table: "Intents"),
                    systemImageName: "photo.badge.plus")
        AppShortcut(intent: PausarDescargasIntents(),
                    phrases: ["Pausar las descargas de \(.applicationName)"],
                    shortTitle: LocalizedStringResource("Pausar descargas", table: "Intents"),
                    systemImageName: "pause.circle")
        AppShortcut(intent: ReanudarDescargasIntents(),
                    phrases: ["Reanudar las descargas de \(.applicationName)"],
                    shortTitle: LocalizedStringResource("Reanudar descargas", table: "Intents"),
                    systemImageName: "play.circle")
        AppShortcut(intent: EstadoMemoriaIntents(),
                    phrases: ["Cuánta memoria usa \(.applicationName)",
                              "Estado de memoria de \(.applicationName)"],
                    shortTitle: LocalizedStringResource("Estado de memoria", table: "Intents"),
                    systemImageName: "memorychip")
    }
}
#endif
