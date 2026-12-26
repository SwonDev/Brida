import Foundation
import Synchronization
import Observation

/// Preferencia de idioma que comparte la App, el Core y los procesos auxiliares.
public enum SeleccionIdiomaApp: String, CaseIterable, Identifiable, Sendable {
    case sistema = "system"
    case espanol = "es"
    case ingles = "en"
    case chinoSimplificado = "zh-Hans"

    public var id: String { rawValue }
}

/// Almacenamiento pequeño e inyectable para que la elección no dependa de un
/// dominio persistente durante pruebas y capturas.
public protocol AlmacenPreferenciaIdioma: Sendable {
    func idiomaGuardado() -> String?
    func guardarIdioma(_ idioma: String?)
}

public struct PreferenciasIdiomaUsuario: AlmacenPreferenciaIdioma, @unchecked Sendable {
    /// Preferencia de macOS con el idioma de una sola app.
    static let claveIdiomasDeMacOS = "AppleLanguages"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults? = nil) {
        self.defaults = defaults ?? Self.principales()
    }

    /// Las preferencias de la App, también desde la barra.
    public static func principales() -> UserDefaults {
        UserDefaults(suiteName: suitePrincipal(para: Bundle.main.bundleIdentifier ?? "app.brida")) ?? .standard
    }

    /// La barra vive en un proceso con el sufijo `.barra`; ambos procesos
    /// consultan el dominio de preferencias de la App que la contiene.
    public static func suitePrincipal(para identificador: String) -> String {
        identificador.hasSuffix(".barra") ? String(identificador.dropLast(".barra".count)) : identificador
    }

    public func idiomaGuardado() -> String? {
        defaults.string(forKey: IdiomaApp.clavePreferencia)
    }

    public func guardarIdioma(_ idioma: String?) {
        if let idioma {
            defaults.set(idioma, forKey: IdiomaApp.clavePreferencia)
        } else {
            defaults.removeObject(forKey: IdiomaApp.clavePreferencia)
        }
        // Los menús y paneles que pinta macOS siguen el idioma de la app desde el siguiente arranque.
        if let idioma, idioma != SeleccionIdiomaApp.sistema.rawValue {
            defaults.set([idioma], forKey: Self.claveIdiomasDeMacOS)
        } else {
            defaults.removeObject(forKey: Self.claveIdiomasDeMacOS)
        }
    }
}

public final class PreferenciasIdiomaEnMemoria: AlmacenPreferenciaIdioma, @unchecked Sendable {
    private let bloqueo = NSLock()
    private var valor: String?

    public init(valorInicial: String? = nil) {
        valor = valorInicial
    }

    public func idiomaGuardado() -> String? {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        return valor
    }

    public func guardarIdioma(_ idioma: String?) {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        valor = idioma
    }
}

@Observable
public final class IdiomaApp {
    public static let clavePreferencia = "brida.idioma.seleccion"

    @ObservationIgnored private let almacen: any AlmacenPreferenciaIdioma
    @ObservationIgnored private var activoEnProceso = false

    public var seleccion: SeleccionIdiomaApp {
        didSet {
            guard seleccion != oldValue else { return }
            almacen.guardarIdioma(seleccion.rawValue)
            if activoEnProceso { RegistroIdiomaActivo.compartido.poner(seleccion) }
        }
    }

    public init(almacen: (any AlmacenPreferenciaIdioma)? = nil, activar: Bool = false) {
        let almacenamiento = almacen ?? Self.almacenPredeterminado()
        self.almacen = almacenamiento
        let valorGuardado = almacenamiento.idiomaGuardado()
        seleccion = valorGuardado.flatMap(SeleccionIdiomaApp.init(rawValue:)) ?? .sistema
        if let valorGuardado, SeleccionIdiomaApp(rawValue: valorGuardado) == nil {
            almacenamiento.guardarIdioma(nil)
        }
        if activar { activarParaProceso() }
    }

    /// La localización efectiva. «Sistema» sigue las preferencias actuales de macOS.
    public var locale: Locale {
        Self.locale(para: seleccion)
    }

    public func activarParaProceso() {
        activoEnProceso = true
        RegistroIdiomaActivo.compartido.poner(seleccion)
    }

    /// Vuelve a leer la preferencia al abrir el panel auxiliar de la barra.
    public func recargar() {
        seleccion = almacen.idiomaGuardado().flatMap(SeleccionIdiomaApp.init(rawValue:)) ?? .sistema
    }

    public static var localeActiva: Locale {
        if let seleccion = RegistroIdiomaActivo.compartido.leer() {
            return seleccion == .sistema ? LocaleReciente.delMac : locale(para: seleccion)
        }
        if ejecucionAislada { return Locale(identifier: "es") }
        let valor = PreferenciasIdiomaUsuario().idiomaGuardado()
        return locale(para: valor.flatMap(SeleccionIdiomaApp.init(rawValue:)) ?? .sistema)
    }

    public static var codigoActivoEnProceso: String {
        let registro = RegistroIdiomaActivo.compartido.leer()
        let aislado = ejecucionAislada
        let almacen: any AlmacenPreferenciaIdioma = registro == nil && !aislado
            ? PreferenciasIdiomaUsuario()
            : PreferenciasIdiomaEnMemoria()
        return codigoActivo(
            registro: registro,
            almacen: almacen,
            aislado: aislado,
            localeSistema: localeDelMac()
        )
    }

    /// Resuelve el idioma con dependencias explícitas para poder comprobar el camino del proceso auxiliar.
    public static func codigoActivo(
        registro: SeleccionIdiomaApp?,
        almacen: any AlmacenPreferenciaIdioma,
        aislado: Bool,
        localeSistema: Locale
    ) -> String {
        if let registro {
            return registro == .sistema ? codigoCatalogo(for: localeSistema) : registro.rawValue
        }
        if aislado { return "es" }
        let seleccion = almacen.idiomaGuardado().flatMap(SeleccionIdiomaApp.init(rawValue:)) ?? .sistema
        return seleccion == .sistema ? codigoCatalogo(for: localeSistema) : seleccion.rawValue
    }

    public static func locale(para seleccion: SeleccionIdiomaApp) -> Locale {
        elegidos[seleccion] ?? localeDelMac()
    }

    /// Cada texto de la interfaz pregunta por el suyo: se crean una vez.
    private static let elegidos = Dictionary(uniqueKeysWithValues: SeleccionIdiomaApp.allCases
        .filter { $0 != .sistema }.map { ($0, Locale(identifier: $0.rawValue)) })

    /// El idioma del Mac. Al volver a «Sistema» tras haber elegido otro, el de esta ejecución sigue siendo el elegido
    /// hasta reiniciar: manda la lista de idiomas preferidos, que sí cambia al momento.
    static func localeDelMac(idiomas: [String] = Locale.preferredLanguages,
                             actual: Locale = .autoupdatingCurrent) -> Locale {
        guard let preferido = idiomas.first.map({ Locale(identifier: $0) }),
              preferido.language.languageCode != actual.language.languageCode else { return actual }
        return preferido
    }

    /// Reduce cualquier preferencia del sistema al catálogo disponible más cercano.
    public static func codigoCatalogo(for locale: Locale) -> String {
        let componentes = locale.language
        let idioma = componentes.languageCode?.identifier.lowercased()
        if idioma == "zh" { return "zh-Hans" }
        if idioma == "en" { return "en" }
        if idioma == "es" { return "es" }
        return "es"
    }

    private static func almacenPredeterminado() -> any AlmacenPreferenciaIdioma {
        if ejecucionAislada { return PreferenciasIdiomaEnMemoria() }
        return PreferenciasIdiomaUsuario()
    }

    private static var ejecucionAislada: Bool {
        let entorno = ProcessInfo.processInfo.environment
        return entorno["GESTOR_PRUEBA"] != nil || entorno["BRIDA_PRUEBAS"] == "1"
    }
}

/// El idioma del Mac, leído como mucho una vez por segundo: cada texto de la interfaz lo pregunta y sale de las
/// preferencias de macOS.
private enum LocaleReciente {
    private static let leido = Mutex<(cuando: ContinuousClock.Instant, valor: Locale)?>(nil)

    static var delMac: Locale {
        leido.withLock { guardado in
            if let guardado, guardado.cuando.duration(to: .now) < .seconds(1) { return guardado.valor }
            let valor = IdiomaApp.localeDelMac()
            guardado = (.now, valor)
            return valor
        }
    }
}

/// Registro del idioma activo del proceso. La app usa siempre la instancia por
/// defecto; es local de tarea para que cada prueba que cambia el idioma trabaje
/// con su propio registro y no afecte a las que corren a la vez.
final class RegistroIdiomaActivo: @unchecked Sendable {
    @TaskLocal static var compartido = RegistroIdiomaActivo()

    private let bloqueo = NSLock()
    private var seleccion: SeleccionIdiomaApp?

    func poner(_ nueva: SeleccionIdiomaApp) {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        seleccion = nueva
    }

    func leer() -> SeleccionIdiomaApp? {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        return seleccion
    }

    /// Solo para pruebas: devuelve el registro a su estado inicial, para que
    /// `IdiomaApp.localeActiva` no arrastre el idioma de una prueba a otra.
    func restablecer() {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        seleccion = nil
    }
}
