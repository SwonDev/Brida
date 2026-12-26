//
//  PreferenciasApp.swift — preferencias propias de presentación (DESIGN.md)
//
//  macOS no admite Dynamic Type: el tamaño de texto tiene cinco pasos, los de
//  `TamanoTextoBrida`, que siguen también la barra de menús y el widget. El fondo puede ser animado, estático o ninguno. El estilo
//  es un tema con las piezas que la persona le cambie, y el icono del
//  Dock va aparte. Todo se conserva entre arranques, salvo `--tema=` e
//  `--icono=`, que solo valen para la ejecución en curso.
//

import GestorModelosCore
import SwiftUI

/// Modo del fondo de la ventana.
enum ModoFondo: String, CaseIterable, Sendable {
    case animado, estatico, ninguno

    var titulo: String {
        switch self {
        case .animado: return TextosZona02b.texto("zona02b.preferenciasappswift.001")
        case .estatico: return TextosZona02b.texto("zona02b.preferenciasappswift.002")
        case .ninguno: return TextosZona02b.texto("zona02b.preferenciasappswift.003")
        }
    }
}

@Observable
@MainActor
final class PreferenciasApp {
    typealias GuardarTema = @MainActor (TemaBrida) -> Bool
    private static let claveTamano = TamanoTextoBrida.clavePreferencia
    private static let claveFondo = "fondoModo"
    private static let claveMira = "miraNavegacion"
    /// Avisos locales. Solo Ajustes puede pedir el permiso.
    static let claveAvisos = PreferenciasAvisosBrida.claveActivados
    static let claveTema = PreferenciasAspecto.claveTema
    static let claveIcono = "iconoDock"
    static let claveIconoConEstilo = "iconoConEstilo"
    static let claveIconoColeccion = "iconoColeccion"
    /// Lo que Brida dejó puesto en el Finder; lo escribe `IconoFinder`.
    static let claveIconoFinder = "iconoFinder"
    private static let claveSonidos = SonidosBrida.clavePreferencia
    private static let claveGuardarSiempreGeneraciones = "guardarSiempreGeneraciones"
    static let claveTerminal = TerminalElegido.clavePreferencia
    static let claveChatConHerramientas = HarnessChat.clavePreferencia
    private static let claveModoSeguro = ModoSeguro.clavePreferencia
    nonisolated private static var claveIndexarChatsSpotlight: String { "indexarChatsSpotlight" }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let coleccion: ColeccionIconos
    @ObservationIgnored private var ajustandoIcono = false
    @ObservationIgnored private let guardarTema: GuardarTema
    /// Atajos reasignados: el menú los lee al construirse y se aplican sin reiniciar.
    let atajos: AlmacenAtajos
    /// Cambios de ajustes registrados con su valor anterior y posterior.
    @ObservationIgnored private let deshacer: PilaDeshacer
    @ObservationIgnored private var aplicandoDeshacer = false
    @ObservationIgnored private var temaPrevio: TemaBrida = .brida

    var tamanoTexto: Estilo.TamanoTexto {
        didSet {
            defaults.set(tamanoTexto.rawValue, forKey: Self.claveTamano)
            Estilo.tamanoActual = tamanoTexto
            avisarALaBarra()
        }
    }

    var fondo: ModoFondo {
        didSet { defaults.set(fondo.rawValue, forKey: Self.claveFondo) }
    }

    /// Dónde se abren los programas.
    var terminal: TerminalElegido {
        didSet { defaults.set(terminal.rawValue, forKey: Self.claveTerminal) }
    }

    /// Si las conversaciones nuevas empiezan con las herramientas de Brida.
    var chatConHerramientas: Bool {
        didSet { defaults.set(chatConHerramientas, forKey: Self.claveChatConHerramientas) }
    }

    /// El estilo entero: el tema y las piezas cambiadas. Cambiarlo de una vez se deshace de una vez.
    var aspecto: AspectoBrida {
        get { AspectoBrida(tema: tema, piezas: piezas) }
        set {
            guard newValue != aspecto else { return }
            let antes = aspecto
            aplicarAspectoSinRegistro(newValue)
            guard aspecto == newValue else { return }
            deshacer.registrarVerificado(
                titulo: TextosZona02b.texto("zona02b.preferenciasappswift.007"), tipo: .ajustes,
                antes: antes, despues: newValue,
                actual: { [weak self] in self?.aspecto },
                aplicar: { [weak self] valor in
                    self?.aplicarAspectoSinRegistro(valor)
                    return self?.aspecto == valor
                })
        }
    }

    /// Cambia de tema, y de acento si es «Brida», sin tocar las demás piezas.
    func elegir(_ base: BaseEstilo) { aspecto = AspectoBrida(base: base, piezas: piezas) }

    /// Las piezas que la persona cambió al tema.
    var piezas: AspectoBrida.Piezas {
        didSet {
            guard piezas != oldValue else { return }
            PreferenciasAspecto.guardarPiezas(piezas, en: defaults)
            publicarAspecto()
        }
    }

    private func aplicarAspectoSinRegistro(_ valor: AspectoBrida) {
        if valor.tema != tema {
            guard aplicarTemaSinRegistro(valor.tema) else { return }
        }
        piezas = valor.piezas
        publicarAspecto()
    }

    /// Lo pinta la ventana y se avisa a la barra de menús.
    private func publicarAspecto() {
        TemaActivo.compartido.aspecto = aspecto
        aplicarIcono()
        avisarALaBarra()
    }

    private func avisarALaBarra() {
        guard defaults === UserDefaults.standard, !ArgumentosCaptura.esCaptura else { return }
        DistributedNotificationCenter.default().postNotificationName(
            PreferenciasAspecto.avisoCambio, object: nil, userInfo: nil, deliverImmediately: true)
    }

    /// Estilos con nombre que la persona guardó.
    var estilosGuardados: [EstiloGuardado] {
        didSet { PreferenciasAspecto.guardar(estilosGuardados, en: defaults) }
    }

    /// Ver el cristal en Brida aunque macOS reduzca la transparencia.
    var cristalSiempre: Bool {
        didSet {
            defaults.set(cristalSiempre, forKey: PreferenciasAspecto.claveCristalSiempre)
            TransparenciaPropia.aplicar(siempre: cristalSiempre)
        }
    }

    /// Marca que acompaña al puntero en la barra lateral.
    var miraNavegacion: Bool {
        didSet { defaults.set(miraNavegacion, forKey: Self.claveMira) }
    }

    /// Cuánto se mueve Brida. Se publica en `MovimientoActivo`, de donde lo lee todo lo demás.
    var movimiento: AjusteMovimiento {
        didSet {
            defaults.set(movimiento.rawValue, forKey: AjusteMovimiento.clavePreferencia)
            MovimientoActivo.compartido.ajuste = movimiento
        }
    }

    /// Tema de la interfaz. Se publica en `TemaActivo`, que es lo que lee
    /// `Estilo.acento`; quien lo cambie lo envuelve en el fundido estándar.
    var tema: TemaBrida {
        didSet {
            if aplicandoDeshacer {
                publicarAspecto()
                temaPrevio = tema
                return
            }
            guard guardarTema(tema) else {
                let fallido = tema
                let anterior = oldValue
                aplicandoDeshacer = true
                tema = anterior
                aplicandoDeshacer = false
                deshacer.mostrarAviso(TextosZona02b.texto("zona02b.preferenciasappswift.006", [String(describing: (fallido.titulo)), String(describing: (anterior.titulo))]))
                return
            }
            publicarAspecto()
            guard tema != temaPrevio else {
                temaPrevio = tema
                return
            }
            let antes = temaPrevio
            let despues = tema
            temaPrevio = tema
            deshacer.registrarVerificado(
                titulo: TextosZona02b.texto("zona02b.preferenciasappswift.007"), tipo: .ajustes, antes: antes, despues: despues,
                actual: { [weak self] in self?.tema },
                aplicar: { [weak self] valor in self?.aplicarTemaSinRegistro(valor) ?? false })
        }
    }

    private func aplicarTemaSinRegistro(_ valor: TemaBrida) -> Bool {
        guard guardarTema(valor) else {
            deshacer.mostrarAviso(TextosZona02b.texto("zona02b.preferenciasappswift.008"))
            return false
        }
        aplicandoDeshacer = true
        tema = valor
        aplicandoDeshacer = false
        return true
    }

    /// Avisos locales activados.
    var avisosActivados: Bool {
        didSet { defaults.set(avisosActivados, forKey: Self.claveAvisos) }
    }

    /// Interruptor de cada tipo de aviso. Apagado no borra lo publicado: solo
    /// deja de avisar. El general sigue siendo el permiso del sistema.
    var avisosPorTipo: [String: Bool] {
        didSet { PreferenciasAvisosBrida.guardar(activos: avisosPorTipo, defaults: defaults) }
    }

    func avisosActivos(para tipo: TipoAvisoBrida) -> Bool {
        avisosPorTipo[tipo.rawValue] ?? true
    }

    func fijarAvisos(_ activo: Bool, para tipo: TipoAvisoBrida) {
        avisosPorTipo[tipo.rawValue] = activo
    }

    /// Icono fijo del Dock, para quien no lo quiere a juego con el estilo.
    var iconoDock: BaseEstilo {
        didSet {
            defaults.set(iconoDock.rawValue, forKey: Self.claveIcono)
            aplicarIcono()
        }
    }

    /// El icono del Dock cambia con el estilo («Como el estilo»).
    var iconoConEstilo: Bool {
        didSet {
            defaults.set(iconoConEstilo, forKey: Self.claveIconoConEstilo)
            aplicarIcono()
        }
    }

    /// Icono de la colección elegido, o `nil` si el Dock no lleva uno de la colección.
    /// Si el guardado ya no existe en el manifiesto, vuelve a «Como el estilo» sin avisos.
    var iconoColeccion: String? {
        didSet {
            guard !ajustandoIcono else { return }
            if let id = iconoColeccion, coleccion.icono(id) == nil {
                ajustandoIcono = true
                iconoColeccion = nil
                iconoConEstilo = true
                ajustandoIcono = false
                defaults.removeObject(forKey: Self.claveIconoColeccion)
                return
            }
            guard iconoColeccion != oldValue else { return }
            if let id = iconoColeccion {
                defaults.set(id, forKey: Self.claveIconoColeccion)
            } else {
                defaults.removeObject(forKey: Self.claveIconoColeccion)
            }
            aplicarIcono()
        }
    }

    /// El icono que toca ahora en el Dock: el de la captura, el del estilo, uno de la colección o uno fijo de antes.
    var destinoIcono: IconoDock.Elegido {
        if IconoDock.argumento != nil { return .estilo(iconoDock) }
        if iconoConEstilo { return .estilo(aspecto.base) }
        if let id = iconoColeccion {
            return coleccion.icono(id) == nil ? .estilo(aspecto.base) : .coleccion(id)
        }
        return .estilo(iconoDock)
    }

    /// Pone en el Dock el icono que toca, con el fundido de siempre.
    func aplicarIcono(animar: Bool = true) {
        IconoDock.aplicar(destinoIcono, animar: animar, coleccion: coleccion)
    }

    /// «Como el estilo»: el Dock vuelve a acompañar al estilo elegido.
    func usarIconoDelEstilo() {
        if !iconoConEstilo { iconoConEstilo = true }
        if iconoColeccion != nil { iconoColeccion = nil }
    }

    /// Fija un icono de la colección. Si ya no existe, vuelve a «Como el estilo».
    func elegirIconoDeColeccion(_ id: String) {
        guard coleccion.icono(id) != nil else {
            usarIconoDelEstilo()
            return
        }
        guard iconoColeccion != id || iconoConEstilo else {
            // Ya estaba elegido: vuelve a intentarlo en el Finder si macOS no dejó.
            aplicarIcono()
            return
        }
        if iconoColeccion != id { iconoColeccion = id }
        if iconoConEstilo { iconoConEstilo = false }
    }

    /// Deja el icono del Dock como lo traiga una copia restaurada, sin avisos.
    func restaurarIcono(icono: String?, conEstilo: Bool?, coleccion id: String?) {
        if let base = icono.flatMap(BaseEstilo.init(rawValue:)), base != iconoDock { iconoDock = base }
        if let id {
            if coleccion.icono(id) != nil {
                if iconoColeccion != id { iconoColeccion = id }
                if iconoConEstilo != (conEstilo ?? false) { iconoConEstilo = conEstilo ?? false }
            } else {
                usarIconoDelEstilo()
            }
        } else {
            if iconoColeccion != nil { iconoColeccion = nil }
            let conEstiloFinal = conEstilo ?? false
            if iconoConEstilo != conEstiloFinal { iconoConEstilo = conEstiloFinal }
        }
    }

    /// Sonidos de interfaz, desactivados por defecto.
    var sonidosInterfaz: Bool {
        didSet { defaults.set(sonidosInterfaz, forKey: Self.claveSonidos) }
    }

    /// Por defecto las salidas se guardan como efímeras durante 24 horas.
    var guardarSiempreGeneraciones: Bool {
        didSet { defaults.set(guardarSiempreGeneraciones, forKey: Self.claveGuardarSiempreGeneraciones) }
    }

    /// Modo seguro: la app arranca sin cargar motores ni lanzar trabajos. Al
    /// activarlo no se relanza nada; solo se congela el Estudio y la cola.
    var modoSeguro: Bool {
        didSet { defaults.set(modoSeguro, forKey: Self.claveModoSeguro) }
    }

    /// Privacidad: publicar las conversaciones del Asistente en Spotlight.
    /// Activado por omisión; el título automático nunca se publica, el
    /// renombrado por la persona sí.
    var indexarChatsSpotlight: Bool {
        didSet { defaults.set(indexarChatsSpotlight, forKey: Self.claveIndexarChatsSpotlight) }
    }

    /// Lectura sin instanciar la preferencia: la usan el índice y el chat.
    nonisolated static func indexarChatsEnSpotlight(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: claveIndexarChatsSpotlight) as? Bool ?? true
    }

    init(defaults: UserDefaults = .standard, deshacer: PilaDeshacer = .compartida,
         guardarTema: GuardarTema? = nil, coleccion: ColeccionIconos = .compartida) {
        self.defaults = defaults
        self.coleccion = coleccion
        self.deshacer = deshacer
        self.guardarTema = guardarTema ?? { tema in
            let anterior = defaults.object(forKey: Self.claveTema)
            defaults.set(tema.rawValue, forKey: Self.claveTema)
            guard defaults.string(forKey: Self.claveTema) == tema.rawValue else {
                if let anterior { defaults.set(anterior, forKey: Self.claveTema) }
                else { defaults.removeObject(forKey: Self.claveTema) }
                return false
            }
            return true
        }
        atajos = AlmacenAtajos(defaults: defaults)
        let tamanoGuardado = Estilo.TamanoTexto.guardado(en: defaults)
        let tamano = ArgumentosCaptura.tamanoTexto() ?? tamanoGuardado
        tamanoTexto = tamano
        fondo = ModoFondo(rawValue: defaults.string(forKey: Self.claveFondo) ?? "") ?? .animado
        terminal = TerminalElegido.guardado(en: defaults)
        chatConHerramientas = HarnessChat.deSerie(en: defaults) != nil
        miraNavegacion = defaults.object(forKey: Self.claveMira) as? Bool ?? true
        movimiento = AjusteMovimiento.guardado(en: defaults)
        avisosActivados = defaults.object(forKey: Self.claveAvisos) as? Bool ?? false
        let apagados = PreferenciasAvisosBrida.tiposDesactivados(defaults: defaults)
        avisosPorTipo = Dictionary(uniqueKeysWithValues: TipoAvisoBrida.allCases.map {
            ($0.rawValue, !apagados.contains($0.rawValue))
        })
        // En `init` no corre `didSet`: los argumentos de captura no se guardan.
        let inicial = AspectoBrida.inicial(defaults)
        tema = inicial.tema
        temaPrevio = inicial.tema
        piezas = inicial.piezas
        estilosGuardados = PreferenciasAspecto.guardados(defaults)
        let siempre = defaults.object(forKey: PreferenciasAspecto.claveCristalSiempre) as? Bool ?? false
        cristalSiempre = siempre
        let icono = BaseEstilo(rawValue: defaults.string(forKey: Self.claveIcono) ?? "") ?? .brida
        iconoDock = IconoDock.argumento ?? icono
        let idColeccion = defaults.string(forKey: Self.claveIconoColeccion)
        let coleccionValida = idColeccion.flatMap { coleccion.icono($0) == nil ? nil : $0 }
        let coleccionPerdida = idColeccion != nil && coleccionValida == nil
        if coleccionPerdida {
            // El icono guardado ya no existe: vuelve a «Como el estilo» sin avisos.
            defaults.removeObject(forKey: Self.claveIconoColeccion)
            defaults.set(true, forKey: Self.claveIconoConEstilo)
        }
        iconoColeccion = coleccionValida
        if coleccionPerdida {
            iconoConEstilo = true
        } else if coleccionValida != nil {
            iconoConEstilo = defaults.object(forKey: Self.claveIconoConEstilo) as? Bool ?? false
        } else {
            // Quien ya eligió un icono lo conserva; para los demás, el Dock acompaña al estilo.
            iconoConEstilo = defaults.object(forKey: Self.claveIconoConEstilo) as? Bool
                ?? (defaults.string(forKey: Self.claveIcono) == nil)
        }
        sonidosInterfaz = defaults.object(forKey: Self.claveSonidos) as? Bool ?? false
        guardarSiempreGeneraciones = defaults.object(forKey: Self.claveGuardarSiempreGeneraciones) as? Bool ?? false
        modoSeguro = defaults.object(forKey: Self.claveModoSeguro) as? Bool ?? false
        indexarChatsSpotlight = defaults.object(forKey: Self.claveIndexarChatsSpotlight) as? Bool ?? true
        Estilo.tamanoActual = tamano
        TransparenciaPropia.aplicar(siempre: siempre)
        TemaActivo.compartido.aspecto = inicial
        MovimientoActivo.compartido.ajuste = movimiento
        MovimientoActivo.compartido.forzado = ReduccionMovimientoBrida.pedida()
    }

    /// Recoge lo que haya cambiado en las preferencias guardadas sin pasar por esta ventana.
    func releer() {
        let guardadas = PreferenciasApp(defaults: defaults, deshacer: deshacer, coleccion: coleccion)
        func recoger<Valor: Equatable>(_ campo: ReferenceWritableKeyPath<PreferenciasApp, Valor>) {
            if self[keyPath: campo] != guardadas[keyPath: campo] { self[keyPath: campo] = guardadas[keyPath: campo] }
        }
        recoger(\.tamanoTexto)
        recoger(\.fondo)
        recoger(\.tema)
        recoger(\.piezas)
        recoger(\.estilosGuardados)
        recoger(\.cristalSiempre)
        recoger(\.terminal)
        recoger(\.chatConHerramientas)
        recoger(\.miraNavegacion)
        recoger(\.movimiento)
        recoger(\.avisosPorTipo)
        recoger(\.iconoDock)
        recoger(\.iconoConEstilo)
        recoger(\.iconoColeccion)
        recoger(\.sonidosInterfaz)
        recoger(\.guardarSiempreGeneraciones)
        recoger(\.modoSeguro)
    }

    func fuente(_ rol: Estilo.RolTexto) -> Font {
        Estilo.fuente(rol, tamano: tamanoTexto)
    }
}
