//
//  IndexadorSpotlightBrida.swift — índice de Spotlight con reconciliación
//
//  Publica modelos, LoRAs, generaciones y chats en el índice local del sistema
//  y retira lo que ya no existe. El publicador es inyectable: las pruebas
//  recorren indexado, desindexado y reconciliación sin tocar CoreSpotlight.
//  Nunca publica prompts, mensajes ni rutas de archivo.
//

import CoreSpotlight
import Foundation
import GestorModelosCore
import os

// MARK: - Publicador

/// Superficie mínima del índice del sistema. El doble de pruebas registra
/// exactamente lo mismo que se habría enviado a CoreSpotlight.
@MainActor
protocol PublicadorSpotlightBrida: AnyObject {
    func indexar(_ elementos: [ElementoSpotlightBrida]) async throws
    func desindexar(_ identificadores: [String]) async throws
    func desindexarTodo() async throws
}

/// Publicador que no hace nada: lo usa el índice compartido bajo pruebas.
@MainActor
final class PublicadorSpotlightInerte: PublicadorSpotlightBrida {
    func indexar(_ elementos: [ElementoSpotlightBrida]) async throws {}
    func desindexar(_ identificadores: [String]) async throws {}
    func desindexarTodo() async throws {}
}

/// Lo que la Galería necesita del índice, inyectable en pruebas.
@MainActor
protocol IndexadorSpotlightGaleriaBrida: AnyObject {
    func indexarGeneraciones(_ elementos: [ElementoGaleria])
    func desindexarGeneraciones(_ elementos: [ElementoGaleria])
}

/// Publicador real. Usa el índice por omisión de la app.
@MainActor
final class PublicadorSpotlightSistema: PublicadorSpotlightBrida {
    private let registro = Logger(subsystem: IdentidadBrida.aplicacion, category: "spotlight")

    func indexar(_ elementos: [ElementoSpotlightBrida]) async throws {
        guard !elementos.isEmpty else { return }
        do {
            try await CSSearchableIndex.default().indexSearchableItems(elementos.map { $0.item() })
            registro.info("Spotlight indexó \(elementos.count, privacy: .public) ítems")
        } catch {
            registro.error("Spotlight rechazó la indexación: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    func desindexar(_ identificadores: [String]) async throws {
        guard !identificadores.isEmpty else { return }
        try await CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: identificadores)
    }

    func desindexarTodo() async throws {
        try await CSSearchableIndex.default().deleteAllSearchableItems()
    }
}

// MARK: - Indexador

@MainActor
final class IndexadorSpotlightBrida {
    /// El índice de la app. En un proceso de pruebas es inerte y con preferencias
    /// en memoria: ni toca CoreSpotlight ni escribe en el dominio estándar. Las
    /// pruebas del indexador inyectan su propio publicador.
    static let compartido: IndexadorSpotlightBrida = {
        guard AlmacenBrida.esProcesoDePruebas() else { return IndexadorSpotlightBrida() }
        return IndexadorSpotlightBrida(publicador: PublicadorSpotlightInerte(),
                                       defaults: DefaultsDePrueba.paraProceso())
    }()

    private static let claveIdentificadores = "spotlight.identificadores.v1"

    private let publicador: any PublicadorSpotlightBrida
    private let defaults: UserDefaults
    private let permiteIndexarChats: @MainActor () -> Bool

    init(publicador: any PublicadorSpotlightBrida = PublicadorSpotlightSistema(),
         defaults: UserDefaults = .standard,
         permiteIndexarChats: @escaping @MainActor () -> Bool = {
             PreferenciasApp.indexarChatsEnSpotlight()
         }) {
        self.publicador = publicador
        self.defaults = defaults
        self.permiteIndexarChats = permiteIndexarChats
    }

    // MARK: Operaciones asíncronas (pruebas y sincronización)

    /// Indexa un lote y recuerda sus identificadores por dominio.
    func indexarAhora(_ elementos: [ElementoSpotlightBrida]) async throws {
        guard !elementos.isEmpty else { return }
        try await publicador.indexar(elementos)
        var mapa = identificadoresGuardados()
        for dominio in ElementoSpotlightBrida.Dominio.allCases {
            let nuevos = elementos.filter { $0.dominio == dominio }.map(\.identificador)
            guard !nuevos.isEmpty else { continue }
            let actuales = mapa[dominio.rawValue] ?? []
            mapa[dominio.rawValue] = Array(Set(actuales).union(nuevos)).sorted()
        }
        guardarIdentificadores(mapa)
    }

    /// Desindexa identificadores exactos y los olvida.
    func desindexarAhora(_ identificadores: [String]) async throws {
        guard !identificadores.isEmpty else { return }
        try await publicador.desindexar(identificadores)
        let retirados = Set(identificadores)
        var mapa = identificadoresGuardados()
        for (dominio, lista) in mapa {
            mapa[dominio] = lista.filter { !retirados.contains($0) }
        }
        guardarIdentificadores(mapa)
    }

    /// Indexa un dominio completo y retira sus ausentes. Lo usan las
    /// lecturas que sí traen el conjunto entero (inventario y chats).
    func actualizar(
        _ dominio: ElementoSpotlightBrida.Dominio,
        elementos: [ElementoSpotlightBrida]
    ) async {
        do {
            try await indexarAhora(elementos)
            try await reconciliarAhora(dominio, vigentes: Set(elementos.map(\.identificador)))
        } catch {
            // El índice del sistema puede rechazar la escritura; se reintenta
            // en la próxima lectura. La app nunca finge que indexó.
        }
    }

    /// Retira del índice lo que ya no está en el dominio y guarda los vigentes.
    func reconciliarAhora(
        _ dominio: ElementoSpotlightBrida.Dominio, vigentes: Set<String>
    ) async throws {
        let previos = Set(identificadoresGuardados()[dominio.rawValue] ?? [])
        let obsoletos = Array(previos.subtracting(vigentes))
        if !obsoletos.isEmpty {
            try await publicador.desindexar(obsoletos)
        }
        var mapa = identificadoresGuardados()
        mapa[dominio.rawValue] = Array(vigentes).sorted()
        guardarIdentificadores(mapa)
    }

    /// Borra todo el índice y la memoria local. Solo para un reinicio explícito.
    func reiniciarAhora() async throws {
        try await publicador.desindexarTodo()
        defaults.removeObject(forKey: Self.claveIdentificadores)
    }

    // MARK: Lotes de la app (sin esperar)

    func indexar(_ elementos: [ElementoSpotlightBrida]) {
        guard !elementos.isEmpty else { return }
        Task { try? await indexarAhora(elementos) }
    }

    func indexarGeneraciones(_ elementos: [ElementoGaleria]) {
        indexar(ElementoSpotlightBrida.generaciones(elementos))
    }

    /// Publica conversaciones solo si la persona no las ha desactivado en
    /// Ajustes. Al desactivarlas, retira del índice las que ya estaban.
    func indexarChats(_ conversaciones: [ConversacionVLM]) {
        guard permiteIndexarChats() else {
            desindexarChats()
            return
        }
        indexar(ElementoSpotlightBrida.chats(conversaciones))
    }

    /// Actualiza el dominio completo de chats y respeta el ajuste de privacidad.
    func actualizarChats(_ conversaciones: [ConversacionVLM]) async {
        let elementos = permiteIndexarChats() ? ElementoSpotlightBrida.chats(conversaciones) : []
        await actualizar(.chat, elementos: elementos)
    }

    /// Retira todas las conversaciones del índice sin tocar los otros dominios.
    func desindexarChats() {
        Task { try? await reconciliarAhora(.chat, vigentes: []) }
    }

    /// Relee el historial y aplica el ajuste vigente.
    func reindexarChatsDesdeHistorial() {
        Task {
            let conversaciones = (try? DirectorioConversacionesVLM().cargar()) ?? []
            await actualizarChats(conversaciones)
        }
    }

    /// Reacciona al interruptor de Ajustes: al apagarlo retira los chats; al
    /// encenderlo vuelve a publicar el historial con títulos neutros.
    func aplicarPreferenciaChats(_ activa: Bool) {
        if activa { reindexarChatsDesdeHistorial() } else { desindexarChats() }
    }

    /// Retira generaciones borradas. Se pasan los elementos ya leídos para
    /// conservar el tipo con el que se indexaron.
    func desindexarGeneraciones(_ elementos: [ElementoGaleria]) {
        let ids = elementos.map { ElementoSpotlightBrida.generacion($0).identificador }
        guard !ids.isEmpty else { return }
        Task { try? await desindexarAhora(ids) }
    }

    func desindexarChat(_ id: UUID) {
        Task { try? await desindexarAhora([ElementoSpotlightBrida.identificadorChat(id)]) }
    }

    // MARK: Sincronización completa

    /// Punto de arranque: lee las cuatro fuentes y reconcilia cada dominio.
    /// Solo corre una vez por proceso y nunca bloquea la interfaz.
    func sincronizar(almacen: AlmacenApp) async {
        guard !sincronizado, !sincronizando else { return }
        sincronizando = true
        sincronizado = true
        defer { sincronizando = false }

        if almacen.inventario.valor == nil {
            await almacen.cargarInventario()
        }
        if let filas = almacen.inventario.valor {
            await sincronizarDominio(.modelo, elementos: ElementoSpotlightBrida.modelos(filas))
        }
        registro.info("Spotlight: sincronización iniciada")

        if let respuesta = try? await almacen.cliente.generacionesListar(
            ambito: "galeria", limite: 200) {
            await sincronizarDominio(
                .generacion, elementos: ElementoSpotlightBrida.generaciones(respuesta.elementos))
        }

        // La decisión de publicar o retirar respeta el ajuste de privacidad
        // de Ajustes; el título automático nunca se publica.
        let conversaciones = (try? DirectorioConversacionesVLM().cargar()) ?? []
        await actualizarChats(conversaciones)

        // Las LoRA se leen del backend sin tocar el almacén del Estudio ni
        // releer la galería: un solo verbo y ningún efecto lateral en la UI.
        if let recursos = try? await almacen.cliente.recursosGenerar() {
            await sincronizarDominio(.lora, elementos: ElementoSpotlightBrida.loras(recursos))
        }
    }

    private func sincronizarDominio(
        _ dominio: ElementoSpotlightBrida.Dominio,
        elementos: [ElementoSpotlightBrida]
    ) async {
        await actualizar(dominio, elementos: elementos)
    }

    // MARK: Persistencia

    private var sincronizando = false
    private var sincronizado = false
    private let registro = Logger(subsystem: IdentidadBrida.aplicacion, category: "spotlight")

    private func identificadoresGuardados() -> [String: [String]] {
        defaults.dictionary(forKey: Self.claveIdentificadores) as? [String: [String]] ?? [:]
    }

    private func guardarIdentificadores(_ mapa: [String: [String]]) {
        defaults.set(mapa, forKey: Self.claveIdentificadores)
    }
}

extension IndexadorSpotlightBrida: IndexadorSpotlightGaleriaBrida {}
