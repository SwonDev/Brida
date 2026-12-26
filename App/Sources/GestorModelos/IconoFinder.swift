//
//  IconoFinder.swift — el icono elegido de la colección, también en el Finder y en el Dock con la app cerrada
//
//  macOS guarda el icono propio de una app junto a ella, fuera de `Contents`: el sello de la firma no cambia. Lo único
//  que lo rechaza es la comprobación de datos del Finder de `codesign --strict`; por eso quien comprueba la Brida ya
//  instalada usa `--strict=symlinks`. Una actualización trae la app sin él y se vuelve a poner al abrirla.
//

import AppKit
import Observation

@MainActor
@Observable
final class IconoFinder {
    static let compartido = IconoFinder()

    /// macOS no dejó cambiarlo: la app está en una carpeta de otra persona o no tiene permiso para modificarla.
    private(set) var rechazado = false

    @ObservationIgnored private let app: URL?
    @ObservationIgnored private let compilacion: String
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let poner: @Sendable (NSImage?, URL) -> Bool
    /// El último cambio pedido; cada uno espera al anterior.
    @ObservationIgnored private(set) var tarea: Task<Void, Never>?

    init(app: URL? = IconoFinder.appInstalada, compilacion: String? = nil, defaults: UserDefaults = .standard,
         poner: @escaping @Sendable (NSImage?, URL) -> Bool = { NSWorkspace.shared.setIcon($0, forFile: $1.path, options: []) }) {
        self.app = app
        self.compilacion = compilacion ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        self.defaults = defaults
        self.poner = poner
    }

    /// Solo la Brida que la persona tiene en Aplicaciones: ni las pruebas, ni las capturas, ni una copia sin instalar.
    nonisolated static var appInstalada: URL? {
        typealias Seleccion = SeleccionAlmacenFirmaBrida
        let ejecutable = Seleccion.rutaEjecutableActual()
        guard Bundle.main.bundleIdentifier == Seleccion.bundleIDInstalado,
              ProcessInfo.processInfo.environment[Seleccion.variableEntornoAislado] != "1",
              !Seleccion.requiereAlmacenAislado(en: CommandLine.arguments),
              Seleccion.rutasInstaladas().map(Seleccion.rutaNormalizada).contains(ejecutable) else { return nil }
        return Bundle.main.bundleURL
    }

    /// Deja en el Finder el icono de la colección o, con cualquier otro, el del paquete.
    /// Sin `aPeticion` (al abrir la app) no repite un intento que macOS ya rechazó ni pisa un icono puesto a mano.
    func aplicar(_ elegido: IconoDock.Elegido, coleccion: ColeccionIconos, aPeticion: Bool) {
        guard let app else { return }
        let previa = tarea
        tarea = Task {
            await previa?.value
            await cambiar(app, a: elegido, coleccion: coleccion, aPeticion: aPeticion)
        }
    }

    /// Lleva un icono puesto por Brida: hasta que se quite, el archivo de la app no enseña el del paquete.
    var puesto: Bool {
        defaults.string(forKey: PreferenciasApp.claveIconoFinder).map { !$0.hasPrefix(Self.rechazo) } ?? false
    }

    private func cambiar(_ app: URL, a elegido: IconoDock.Elegido, coleccion: ColeccionIconos, aPeticion: Bool) async {
        let guardado = defaults.string(forKey: PreferenciasApp.claveIconoFinder)
        // Lo que macOS llama «Icon\r»: está si la app lleva un icono propio.
        let tienePropio = FileManager.default.fileExists(atPath: app.appendingPathComponent("Icon\r").path)
        guard case .coleccion(let id) = elegido, id != ColeccionIconos.deFabrica, let icono = coleccion.icono(id) else {
            rechazado = false
            guard let guardado else { return }
            if tienePropio, !guardado.hasPrefix(Self.rechazo), await !escribir(nil, en: app) {
                rechazado = true
                return
            }
            defaults.removeObject(forKey: PreferenciasApp.claveIconoFinder)
            return
        }
        let negativa = "\(Self.rechazo)\(id):\(compilacion)"
        if !aPeticion {
            if guardado == negativa { rechazado = true; return }
            if tienePropio, guardado == id || guardado == nil { return }
        }
        guard let imagen = IconoDock.imagen(icono) else { return }
        rechazado = await !escribir(imagen, en: app)
        defaults.set(rechazado ? negativa : id, forKey: PreferenciasApp.claveIconoFinder)
    }

    /// Escribir el icono tarda unos 90 ms: fuera del hilo principal, para no parar la ventana.
    private func escribir(_ imagen: NSImage?, en app: URL) async -> Bool {
        let poner = poner
        return await Task.detached(priority: .utility) { poner(imagen, app) }.value
    }

    private static let rechazo = "no:"
}
