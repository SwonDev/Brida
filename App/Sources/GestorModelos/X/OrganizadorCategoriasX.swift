//
//  OrganizadorCategoriasX.swift — pide categorías al modelo encendido y cuenta qué entraría en cada una
//

import Foundation
import GestorModelosCore
import Observation

@MainActor
@Observable
final class OrganizadorCategoriasX {
    struct Propuesta: Identifiable, Equatable {
        let categoria: CategoriaX
        let elementos: [ElementoX]
        var id: UUID { categoria.id }
    }

    enum Estado: Equatable {
        case inactivo, pensando
        case propuestas([Propuesta])
        /// El modelo contestó, pero nada de lo que propone reúne publicaciones.
        case nada
        case fallo(String)
    }

    private(set) var estado: Estado = .inactivo
    /// De cuántas sin categoría, cuántas ha leído el modelo.
    private(set) var lectura = (leidas: 0, total: 0)
    var marcadas: Set<UUID> = []
    @ObservationIgnored private var tarea: Task<Void, Never>?

    static let claveSolas = "x.categorias.solas"
    private static let claveVez = "x.categorias.solas-vez"
    private static let cada: TimeInterval = 86_400
    /// Con menos sin categoría no compensa; y una categoría que Brida crea sola reúne al menos estas.
    static let minimoSueltas = 12
    static let minimoPorCategoria = 3
    /// Con miles por leer no se espera a la última: con estas ya leídas se puede empezar.
    static let leidasQueBastan = 50
    /// Lo que hay en marcha lo ha empezado Brida, no la hoja.
    @ObservationIgnored private var automatica = false
    /// Cada vez se enseña al modelo otra parte de la lista.
    private var vuelta: Int {
        get { defaults.integer(forKey: Self.claveVuelta) }
        set { defaults.set(newValue, forKey: Self.claveVuelta) }
    }
    private static let claveVuelta = "x.categorias.vuelta"

    /// Brida crea categorías sin que se le pida, cuando hay bastantes publicaciones sin ninguna.
    var solas: Bool { didSet { defaults.set(solas, forKey: Self.claveSolas) } }
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        solas = defaults.object(forKey: Self.claveSolas) as? Bool ?? true
    }

    /// Una vez al día como mucho, con bastante leído: lo que falta por leer no tiene resumen con el que repartirlo.
    func toca(para modelo: ModeloX, ahora: Date = .now) -> Bool {
        let sueltas = Self.sueltas(modelo), leidas = sueltas.count { $0.marcador?.resumen != nil }
        return solas && estado == .inactivo && sueltas.count >= Self.minimoSueltas && (modelo.pendientes == 0 || leidas >= Self.leidasQueBastan)
            && ahora.timeIntervalSince(defaults.object(forKey: Self.claveVez) as? Date ?? .distantPast) >= Self.cada
    }

    /// Pide categorías al modelo y crea las que reúnen bastantes. Devuelve cuántas.
    func organizarSolas(_ modelo: ModeloX, con analizador: AnalizadorGuardadosX, ahora: Date = .now) async -> Int {
        let mia = proponer(para: modelo, con: analizador)
        automatica = true
        await mia.value
        // La hoja se ha abierto mientras tanto y pide las suyas.
        guard automatica, tarea == mia else { return 0 }
        defer { (estado, automatica) = (.inactivo, false) }
        // Con el modelo ocupado o apagado no cuenta: se intenta la próxima vez que lea algo.
        guard case let .propuestas(propuestas) = estado else { return 0 }
        defaults.set(ahora, forKey: Self.claveVez)
        let buenas = propuestas.filter { $0.elementos.count >= Self.minimoPorCategoria }
        guard !buenas.isEmpty, await modelo.guardar(buenas.map(\.categoria)) == nil else { return 0 }
        return buenas.count
    }

    /// Las que aún no están en ninguna categoría.
    static func sueltas(_ modelo: ModeloX) -> [ElementoX] {
        modelo.elementos.filter { modelo.categoriasDe[$0.id]?.isEmpty != false && !$0.soloEnlace }
    }

    /// Al abrir la hoja: lo que Brida estuviera haciendo sola se deja y se empieza de nuevo, a la vista.
    func alAbrir(_ modelo: ModeloX, con analizador: AnalizadorGuardadosX) {
        if estado == .inactivo || automatica { proponer(para: modelo, con: analizador) }
    }

    @discardableResult
    func proponer(para modelo: ModeloX, con analizador: AnalizadorGuardadosX) -> Task<Void, Never> {
        tarea?.cancel()
        automatica = false
        estado = .pensando
        let desde = vuelta
        vuelta = (desde + 1) % 10_000
        let nueva = Task {
            let (sueltas, hechas) = (Self.sueltas(modelo), modelo.categorias.map(\.nombre))
            let (mensaje, leidas) = await AnalizadorGuardadosX.fueraDelHiloPrincipal { OrganizadorX.mensaje(sueltas, hechas: hechas, vuelta: desde) }
            lectura = (leidas, sueltas.count)
            let respuesta = await analizador.consultar(sistema: OrganizadorX.instrucciones(idioma: IdiomaApp.localeActiva.identifier), mensaje)
            guard !Task.isCancelled else { return }
            switch respuesta {
            case let .texto(texto):
                guard let categorias = OrganizadorX.leer(texto, hechas: hechas) else {
                    estado = .fallo(TextosZona02e.t("x.organizar.ilegible"))
                    return
                }
                var propuestas: [Propuesta] = []
                let ids = Set(sueltas.map(\.id))
                for categoria in categorias {
                    let suyos = await modelo.ejemplos(de: categoria).filter { ids.contains($0.id) }
                    if !suyos.isEmpty { propuestas.append(Propuesta(categoria: categoria, elementos: suyos)) }
                }
                guard !Task.isCancelled else { return }
                propuestas.sort { $0.elementos.count > $1.elementos.count }
                marcadas = Set(propuestas.filter { $0.elementos.count > 1 }.map(\.id))
                estado = propuestas.isEmpty ? .nada : .propuestas(propuestas)
            case let .espera(espera):
                estado = .fallo(TextosZona02e.t(espera == .sinModelo ? "x.organizar.sin-modelo" : espera == .ocupado ? "x.organizar.ocupado" : "x.organizar.averiado"))
            }
        }
        tarea = nueva
        return nueva
    }

    /// Crea las marcadas. Devuelve por qué no se pudo, o `nil`.
    func crear(en modelo: ModeloX) async -> String? {
        guard case let .propuestas(propuestas) = estado else { return nil }
        let causa = await modelo.guardar(propuestas.filter { marcadas.contains($0.id) }.map(\.categoria))
        if causa == nil { estado = .inactivo }
        return causa
    }

    func dejar() {
        tarea?.cancel()
        estado = .inactivo
    }
}
