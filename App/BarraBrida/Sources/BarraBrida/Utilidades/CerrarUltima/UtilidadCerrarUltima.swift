//
//  UtilidadCerrarUltima.swift — la app se cierra del todo con su última ventana
//
//  Solo las apps que la persona elige, y pidiéndoselo como hace ⌘Q: si queda algo sin guardar, la app pregunta y no se cierra.
//

import AppKit
import GestorModelosCore
import Observation
import SwiftUI

struct AppEnMarcha: Identifiable, Equatable, Sendable {
    let pid: pid_t
    let id: String
    let nombre: String
}

/// Las apps abiertas, para poder probarlo sin cerrar ninguna.
@MainActor
protocol AppsMac: AnyObject {
    /// Las que tienen icono en el Dock.
    func abiertas() -> [AppEnMarcha]
    /// Le pide que se cierre. No la fuerza.
    func cerrar(_ pid: pid_t)
    func nombre(_ id: String) -> String?
}

@MainActor
final class AppsSistema: AppsMac {
    func abiertas() -> [AppEnMarcha] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, !app.isTerminated, let id = app.bundleIdentifier, let nombre = app.localizedName else { return nil }
            return AppEnMarcha(pid: app.processIdentifier, id: id, nombre: nombre)
        }
    }

    func cerrar(_ pid: pid_t) { NSRunningApplication(processIdentifier: pid)?.terminate() }

    func nombre(_ id: String) -> String? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        let visible = FileManager.default.displayName(atPath: url.path)
        return visible.hasSuffix(".app") ? String(visible.dropLast(4)) : visible
    }
}

@MainActor
@Observable
final class UtilidadCerrarUltima: UtilidadBarra {
    let id = IdUtilidadBarra.cerrarUltima
    private(set) var elegidas: [String] = []
    /// La última que cerró, para que nadie se pregunte dónde está su app.
    private(set) var ultima: (nombre: String, fecha: Date)?
    private(set) var nota: String?

    @ObservationIgnored private let archivo: URL
    @ObservationIgnored private let vigia: any VigiaVentanas
    @ObservationIgnored private let apps: any AppsMac
    @ObservationIgnored private let permisos: any ServicioPermisosUtilidad
    @ObservationIgnored private let espera: Duration
    @ObservationIgnored private var vigiladas: Set<pid_t> = []
    /// Falta el permiso o alguna app aún no contesta: hay que volver a probar.
    @ObservationIgnored private var pendiente = false
    @ObservationIgnored private var pendientes: [pid_t: Task<Void, Never>] = [:]
    @ObservationIgnored private var observadores: [NSObjectProtocol] = []

    /// El Finder no se cierra, y Brida lleva los modelos.
    static let nunca: Set<String> = ["com.apple.finder", IdentidadBrida.aplicacion]

    convenience init(_ entorno: EntornoUtilidad) {
        self.init(carpeta: entorno.carpeta, vigia: VigiaAccesibilidad(), apps: AppsSistema(), permisos: entorno.permisos)
    }

    /// `espera`: lo que se deja pasar tras cerrar una ventana. Una app que cierra su bienvenida para abrir un proyecto se
    /// queda un momento sin ninguna.
    init(carpeta: URL, vigia: any VigiaVentanas, apps: any AppsMac, permisos: any ServicioPermisosUtilidad, espera: Duration = .seconds(2)) {
        archivo = carpeta.appendingPathComponent("apps.json")
        self.vigia = vigia
        self.apps = apps
        self.permisos = permisos
        self.espera = espera
        vigia.alCerrar = { [weak self] in self?.haCerrado($0) }
    }

    var descripcion: String { TextosCerrarUltima.t("ultima.descripcion") }
    var permiso: PermisoUtilidad? { .accesibilidad }
    var motivoPermiso: String? { TextosCerrarUltima.t("ultima.permiso.motivo") }
    var estado: String {
        if let ultima { return TextosCerrarUltima.t("ultima.estado.cerro", ultima.nombre, FormatoNumeros.hora(ultima.fecha)) }
        return elegidas.isEmpty ? TextosCerrarUltima.t("ultima.estado.ninguna") : TextosCerrarUltima.t("ultima.estado.elegidas", elegidas.count)
    }

    // MARK: Vida

    func arrancar() {
        elegidas = (try? Data(contentsOf: archivo)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        ponerAlDia()
    }

    func parar() {
        pendientes.values.forEach { $0.cancel() }
        pendientes = [:]
        vigiladas.forEach(vigia.dejar)
        vigiladas = []
        observadores.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        observadores = []
        elegidas = []
        pendiente = false
        ultima = nil
        nota = nil
    }

    /// El permiso se da fuera de Brida y sin avisar: en cuanto está, se empieza a vigilar.
    func pasada() { if pendiente { ponerAlDia() } }
    func mirar(_ mirada: MiradaUtilidad) { ponerAlDia() }

    func pantalla() -> AnyView { AnyView(VistaCerrarUltima(utilidad: self)) }

    /// Vigila las elegidas que están abiertas y suelta las demás. Sin ninguna elegida no hay ni observadores.
    private func ponerAlDia() {
        observar(!elegidas.isEmpty)
        pendiente = !elegidas.isEmpty
        guard permisos.estado(.accesibilidad) == .concedido else { return }
        let tocan = Set(apps.abiertas().filter { elegidas.contains($0.id) }.map(\.pid))
        for pid in vigiladas.subtracting(tocan) { soltar(pid) }
        // La que aún no contesta se prueba otra vez en la siguiente pasada.
        for pid in tocan.subtracting(vigiladas) where vigia.vigilar(pid) { vigiladas.insert(pid) }
        pendiente = vigiladas != tocan
    }

    private func soltar(_ pid: pid_t) {
        vigia.dejar(pid)
        vigiladas.remove(pid)
        pendientes.removeValue(forKey: pid)?.cancel()
    }

    private func observar(_ si: Bool) {
        guard si == observadores.isEmpty else { return }
        let centro = NSWorkspace.shared.notificationCenter
        guard si else {
            observadores.forEach(centro.removeObserver)
            return observadores = []
        }
        for nombre in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observadores.append(centro.addObserver(forName: nombre, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.ponerAlDia() }
            })
        }
        observadores.append(centro.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.vigia.repasar() }
        })
    }

    // MARK: Cerrar

    private func haCerrado(_ pid: pid_t) {
        guard vigiladas.contains(pid) else { return }
        pendientes[pid]?.cancel()
        pendientes[pid] = Task { [weak self, espera] in
            try? await Task.sleep(for: espera)
            if !Task.isCancelled { self?.cerrarSiNoQueda(pid) }
        }
    }

    private func cerrarSiNoQueda(_ pid: pid_t) {
        pendientes[pid] = nil
        guard let app = apps.abiertas().first(where: { $0.pid == pid }), elegidas.contains(app.id), !vigia.quedanVentanas(pid) else { return }
        ultima = (app.nombre, Date())
        apps.cerrar(pid)
    }

    // MARK: Elegir

    /// Las elegidas, estén abiertas o no, y las abiertas que se pueden elegir.
    var opciones: [(id: String, nombre: String, elegida: Bool)] {
        var nombres: [String: String] = [:]
        for app in apps.abiertas() where !Self.nunca.contains(app.id) { nombres[app.id] = app.nombre }
        for id in elegidas where nombres[id] == nil { nombres[id] = apps.nombre(id) ?? id }
        return nombres.map { ($0.key, $0.value, elegidas.contains($0.key)) }
            .sorted { $0.nombre.localizedStandardCompare($1.nombre) == .orderedAscending }
    }

    func elegir(_ id: String, _ si: Bool) {
        guard !Self.nunca.contains(id) else { return }
        elegidas.removeAll { $0 == id }
        if si { elegidas.append(id) }
        do {
            try FileManager.default.createDirectory(at: archivo.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(elegidas).write(to: archivo, options: .atomic)
            nota = nil
        } catch {
            nota = TextosUtilidades.t("utilidades.fallo.guardar")
        }
        ponerAlDia()
    }
}

enum TextosCerrarUltima: TextosDeUtilidad {
    static let tabla = "UtilidadCerrarUltima"
}
